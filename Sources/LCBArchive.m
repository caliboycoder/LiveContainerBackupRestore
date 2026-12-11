#import "LCBArchive.h"
#import "LCBCommon.h"

#include <AppleArchive/AppleArchive.h>
#include <AppleArchive/AppleEncryptedArchive.h>
#include <errno.h>
#include <fcntl.h>
#include <stdatomic.h>

/// Per-entry fields stored in the archive. Owner and group are left out: every file in an app
/// container belongs to the "mobile" user, and setting them would fail without root.
static const char *const LCBArchiveKeySet = "TYP,PAT,LNK,DEV,DAT,MOD,MTM";
static const uint64_t LCBProgressStep = 4 * 1024 * 1024;
static const uint64_t LCBMaxMetaEntryBytes = 256 * 1024 * 1024;

@interface LCBArchiveJob : NSObject {
  @public
    BOOL includeCaches;
    atomic_bool cancelled;
    uint64_t completed;
    uint64_t lastReported;
    CFAbsoluteTime lastReportTime;
    NSUInteger unsafeEntries;
    NSUInteger failedEntries;
}
@property(nonatomic, copy) LCBByteProgress progress;
@end

@implementation LCBArchiveJob
@end

/// Calls the progress block at most every 4 MB or 0.2 s (always when `force`), which also
/// polls for cancellation.
static int LCBReport(LCBArchiveJob *job, uint64_t done, BOOL force) {
    if (atomic_load(&job->cancelled)) {
        return -1;
    }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (job.progress && (force || done - job->lastReported >= LCBProgressStep || now - job->lastReportTime >= 0.2)) {
        job->lastReported = done;
        job->lastReportTime = now;
        if (!job.progress(done)) {
            atomic_store(&job->cancelled, true);
            return -1;
        }
    }
    return 0;
}

static NSString *LCBPathString(const char *path) {
    return path ? (@(path) ?: @"") : @"";
}

static int LCBWriteMessage(void *arg, AAEntryMessage message, const char *path, void *data) {
    LCBArchiveJob *job = (__bridge LCBArchiveJob *)arg;
    if (atomic_load(&job->cancelled)) {
        return -1;
    }
    switch (message) {
    case AA_ENTRY_MESSAGE_SEARCH_PRUNE_DIR: {
        // An emptied cache folder is still searched so it stays in the archive; its contents
        // are excluded one level down, and their subfolders are pruned.
        LCBPathDecision decision = LCBDecisionForPath(LCBPathString(path), job->includeCaches);
        return decision == LCBPathExclude ? 1 : 0;
    }
    case AA_ENTRY_MESSAGE_SEARCH_EXCLUDE: {
        LCBPathDecision decision = LCBDecisionForPath(LCBPathString(path), job->includeCaches);
        return decision == LCBPathExclude ? 1 : 0;
    }
    case AA_ENTRY_MESSAGE_SEARCH_FAIL:
        LCBLog(@"backup: cannot read %s, skipped", path);
        return 0;
    case AA_ENTRY_MESSAGE_ENCODE_WRITING:
        if (data) {
            const uint64_t *sizes = (const uint64_t *)data; // total, processed
            int r = LCBReport(job, job->completed + sizes[1], NO);
            if (sizes[1] >= sizes[0]) {
                job->completed += sizes[0];
            }
            return r;
        }
        return 0;
    default:
        return 0;
    }
}

static int LCBExtractMessage(void *arg, AAEntryMessage message, const char *path, void *data) {
    LCBArchiveJob *job = (__bridge LCBArchiveJob *)arg;
    if (atomic_load(&job->cancelled)) {
        return -1;
    }
    switch (message) {
    case AA_ENTRY_MESSAGE_EXTRACT_BEGIN: {
        NSString *p = LCBPathString(path);
        if ([p isEqualToString:LCBArchiveMetaDir] || [p hasPrefix:[LCBArchiveMetaDir stringByAppendingString:@"/"]]) {
            return 1; // read separately, never written to disk
        }
        if (!LCBIsRestorablePath(p)) {
            job->unsafeEntries++;
            LCBLog(@"restore: skipped unexpected entry %@", p);
            return 1;
        }
        AAHeader header = (AAHeader)data;
        if (header) {
            int i = AAHeaderGetKeyIndex(header, AA_FIELD_DAT);
            uint64_t size = 0, offset = 0;
            if (i >= 0 && AAHeaderGetFieldBlob(header, (uint32_t)i, &size, &offset) == 0) {
                job->completed += size;
            }
        }
        return LCBReport(job, job->completed, NO);
    }
    case AA_ENTRY_MESSAGE_EXTRACT_FAIL:
        job->failedEntries++;
        LCBLog(@"restore: failed to extract %s", path);
        return 0;
    default:
        return 0;
    }
}

static int LCBWriteHeader(AAArchiveStream stream, const char *path, uint64_t type, uint64_t mode, NSData *blob) {
    AAHeader header = AAHeaderCreate();
    if (!header) {
        return -1;
    }
    int r = AAHeaderSetFieldUInt(header, UINT32_MAX, AA_FIELD_TYP, type);
    if (r >= 0) r = AAHeaderSetFieldString(header, UINT32_MAX, AA_FIELD_PAT, path, strlen(path));
    if (r >= 0) r = AAHeaderSetFieldUInt(header, UINT32_MAX, AA_FIELD_MOD, mode);
    if (r >= 0 && blob) r = AAHeaderSetFieldBlob(header, UINT32_MAX, AA_FIELD_DAT, blob.length);
    if (r >= 0) r = AAArchiveStreamWriteHeader(stream, header);
    if (r >= 0 && blob && blob.length > 0) r = AAArchiveStreamWriteBlob(stream, AA_FIELD_DAT, blob.bytes, blob.length);
    AAHeaderDestroy(header);
    return r < 0 ? -1 : 0;
}

/// Apple Encrypted Archive accepts 20-256 byte passwords. The stored password is
/// "LCBackup-v1:" + the user's password (NFC normalized), so 8 characters are enough and the
/// file can still be opened with `aea decrypt -password-value 'LCBackup-v1:<password>'`.
NSData *LCBPasswordMaterial(NSString *password) {
    NSString *normalized = password.precomposedStringWithCanonicalMapping;
    return [[@"LCBackup-v1:" stringByAppendingString:normalized] dataUsingEncoding:NSUTF8StringEncoding];
}

BOOL LCBIsAcceptablePassword(NSString *password) {
    NSData *material = LCBPasswordMaterial(password);
    return password.length >= LCBMinimumPasswordLength && material.length <= 256;
}

/// Opens `path` and prepares a decryption context. On failure sets *error and returns NULL.
static AAByteStream LCBOpenDecryption(NSString *path, NSString *password, AAByteStream *fileOut, AEAContext *contextOut, NSError **error) {
    *fileOut = NULL;
    *contextOut = NULL;
    AAByteStream file = AAFileStreamOpenWithPath(path.fileSystemRepresentation, O_RDONLY, 0);
    if (!file) {
        if (error) *error = LCBPOSIXError(errno, @"Opening the backup");
        return NULL;
    }
    AEAContext context = AEAContextCreateWithEncryptedStream(file);
    if (!context) {
        AAByteStreamClose(file);
        if (error) *error = LCBMakeError(LCBErrorInvalidBackup, @"This file is not an LiveContainerBackupRestore backup, or it is damaged or incomplete.");
        return NULL;
    }
    if (AEAContextGetFieldUInt(context, AEA_CONTEXT_FIELD_PROFILE) != AEA_PROFILE__HKDF_SHA256_AESCTR_HMAC__SCRYPT__NONE) {
        AEAContextDestroy(context);
        AAByteStreamClose(file);
        if (error) *error = LCBMakeError(LCBErrorInvalidBackup, @"This archive is not password protected the way LiveContainerBackupRestore writes it.");
        return NULL;
    }
    NSData *pw = LCBPasswordMaterial(password);
    if (AEAContextSetFieldBlob(context, AEA_CONTEXT_FIELD_PASSWORD, AEA_CONTEXT_FIELD_REPRESENTATION_RAW, pw.bytes, pw.length) < 0) {
        AEAContextDestroy(context);
        AAByteStreamClose(file);
        if (error) *error = LCBMakeError(LCBErrorWrongPassword, @"The password has an unsupported length.");
        return NULL;
    }
    AAByteStream decrypted = AEADecryptionInputStreamOpen(file, context, 0, 0);
    if (!decrypted) {
        AEAContextDestroy(context);
        AAByteStreamClose(file);
        if (error) *error = LCBMakeError(LCBErrorWrongPassword, @"Wrong password, or the backup is damaged.");
        return NULL;
    }
    *fileOut = file;
    *contextOut = context;
    return decrypted;
}

@implementation LCBArchive

+ (BOOL)writeArchiveAtPath:(NSString *)path
                  password:(NSString *)password
               metaEntries:(NSArray<NSArray *> *)metaEntries
                   sources:(NSArray<LCBArchiveSource *> *)sources
             includeCaches:(BOOL)includeCaches
                  progress:(LCBByteProgress)progress
                     error:(NSError **)error {
    LCBArchiveJob *job = [LCBArchiveJob new];
    job->includeCaches = includeCaches;
    job.progress = progress;

    AAByteStream file = NULL, encrypted = NULL;
    AAArchiveStream archive = NULL;
    AEAContext context = NULL;
    AAFieldKeySet keySet = NULL;
    NSError *failure = nil;
    int savedErrno = 0;

    do {
        file = AAFileStreamOpenWithPath(path.fileSystemRepresentation, O_CREAT | O_RDWR | O_TRUNC, 0644);
        if (!file) {
            failure = LCBPOSIXError(errno, @"Creating the backup file");
            break;
        }
        context = AEAContextCreateWithProfile(AEA_PROFILE__HKDF_SHA256_AESCTR_HMAC__SCRYPT__NONE);
        NSData *pw = LCBPasswordMaterial(password);
        if (!context || AEAContextSetFieldUInt(context, AEA_CONTEXT_FIELD_COMPRESSION_ALGORITHM, AA_COMPRESSION_ALGORITHM_LZFSE) < 0 ||
            AEAContextSetFieldBlob(context, AEA_CONTEXT_FIELD_PASSWORD, AEA_CONTEXT_FIELD_REPRESENTATION_RAW, pw.bytes, pw.length) < 0) {
            failure = LCBMakeError(LCBErrorGeneric, @"Could not set up encryption (password length not supported).");
            break;
        }
        encrypted = AEAEncryptionOutputStreamOpen(file, context, 0, 0);
        archive = encrypted ? AAEncodeArchiveOutputStreamOpen(encrypted, (__bridge void *)job, LCBWriteMessage, 0, 0) : NULL;
        keySet = AAFieldKeySetCreateWithString(LCBArchiveKeySet);
        if (!archive || !keySet) {
            failure = LCBMakeError(LCBErrorGeneric, @"Could not open the archive writer.");
            break;
        }

        // Metadata first, written from memory so secrets never touch the disk unencrypted.
        if (LCBWriteHeader(archive, LCBArchiveMetaDir.fileSystemRepresentation, AA_ENTRY_TYPE_DIR, 0755, nil) < 0) {
            savedErrno = errno;
            failure = LCBMakeError(LCBErrorIO, @"Writing the backup metadata failed.");
            break;
        }
        for (NSArray *entry in metaEntries) {
            NSString *name = entry[0];
            NSData *blob = entry[1];
            NSString *entryPath = [LCBArchiveMetaDir stringByAppendingPathComponent:name];
            if (LCBWriteHeader(archive, entryPath.fileSystemRepresentation, AA_ENTRY_TYPE_REG, 0600, blob) < 0) {
                savedErrno = errno;
                failure = LCBMakeError(LCBErrorIO, @"Writing %@ failed.", name);
                break;
            }
        }
        if (failure) {
            break;
        }

        for (LCBArchiveSource *source in sources) {
            NSString *root = [source.baseDir stringByAppendingPathComponent:source.subpath];
            BOOL isDir = NO;
            if (![NSFileManager.defaultManager fileExistsAtPath:root isDirectory:&isDir] || !isDir) {
                continue;
            }
            if (LCBReport(job, job->completed, YES) < 0) {
                failure = LCBMakeError(LCBErrorCancelled, @"Backup cancelled.");
                break;
            }
            AAPathList list = AAPathListCreateWithDirectoryContents(source.baseDir.fileSystemRepresentation, source.subpath.fileSystemRepresentation,
                                                                    (__bridge void *)job, LCBWriteMessage, 0, 0);
            if (!list) {
                failure = atomic_load(&job->cancelled) ? LCBMakeError(LCBErrorCancelled, @"Backup cancelled.")
                                                       : LCBMakeError(LCBErrorIO, @"Could not list %@.", source.subpath);
                break;
            }
            int r = AAArchiveStreamWritePathList(archive, list, keySet, source.baseDir.fileSystemRepresentation, (__bridge void *)job,
                                                 LCBWriteMessage, 0, 0);
            savedErrno = errno;
            AAPathListDestroy(list);
            if (r < 0) {
                failure = atomic_load(&job->cancelled) ? LCBMakeError(LCBErrorCancelled, @"Backup cancelled.")
                                                       : LCBMakeError(LCBErrorIO, @"Writing %@ into the backup failed.", source.subpath);
                break;
            }
        }
    } while (0);

    if (failure && archive) {
        AAArchiveStreamCancel(archive);
    }
    int closeArchive = archive ? AAArchiveStreamClose(archive) : 0;
    if (!failure && closeArchive < 0) {
        savedErrno = errno;
        failure = LCBMakeError(LCBErrorIO, @"Finishing the archive failed.");
    }
    if (failure && encrypted) {
        AAByteStreamCancel(encrypted);
    }
    int closeEncrypted = encrypted ? AAByteStreamClose(encrypted) : 0;
    if (!failure && closeEncrypted < 0) {
        savedErrno = errno;
        failure = LCBMakeError(LCBErrorIO, @"Finishing the encryption failed.");
    }
    int closeFile = file ? AAByteStreamClose(file) : 0;
    if (!failure && closeFile < 0) {
        savedErrno = errno;
        failure = LCBMakeError(LCBErrorIO, @"Closing the backup file failed.");
    }
    if (keySet) AAFieldKeySetDestroy(keySet);
    if (context) AEAContextDestroy(context);

    if (failure) {
        if (failure.code != LCBErrorCancelled &&
            (savedErrno == ENOSPC || savedErrno == EDQUOT || LCBAvailableBytes(path.stringByDeletingLastPathComponent) < 64 * 1024 * 1024)) {
            failure = LCBMakeError(LCBErrorNoSpace, @"Not enough free space at the backup location.");
        }
        unlink(path.fileSystemRepresentation);
        if (error) *error = failure;
        return NO;
    }
    LCBReport(job, job->completed, YES);
    return YES;
}

+ (NSDictionary<NSString *, NSData *> *)readMetaAtPath:(NSString *)path password:(NSString *)password error:(NSError **)error {
    AAByteStream file = NULL;
    AEAContext context = NULL;
    AAByteStream decrypted = LCBOpenDecryption(path, password, &file, &context, error);
    if (!decrypted) {
        return nil;
    }
    NSMutableDictionary<NSString *, NSData *> *meta = [NSMutableDictionary dictionary];
    NSError *failure = nil;
    AAArchiveStream decoder = AADecodeArchiveInputStreamOpen(decrypted, NULL, NULL, 0, 0);
    if (!decoder) {
        failure = LCBMakeError(LCBErrorInvalidBackup, @"The backup could not be decoded.");
    }
    NSString *prefix = [LCBArchiveMetaDir stringByAppendingString:@"/"];
    while (decoder && !failure) {
        AAHeader header = NULL;
        int r = AAArchiveStreamReadHeader(decoder, &header);
        if (r <= 0) {
            if (r < 0) failure = LCBMakeError(LCBErrorInvalidBackup, @"The backup is damaged (header).");
            break;
        }
        char pathBuf[4096];
        size_t length = 0;
        int pi = AAHeaderGetKeyIndex(header, AA_FIELD_PAT);
        if (pi < 0 || AAHeaderGetFieldString(header, (uint32_t)pi, sizeof(pathBuf), pathBuf, &length) < 0) {
            AAHeaderDestroy(header);
            failure = LCBMakeError(LCBErrorInvalidBackup, @"The backup is damaged (path).");
            break;
        }
        NSString *entryPath = [[NSString alloc] initWithBytes:pathBuf length:length encoding:NSUTF8StringEncoding] ?: @"";
        if ([entryPath isEqualToString:LCBArchiveMetaDir]) {
            AAHeaderDestroy(header);
            continue;
        }
        if (![entryPath hasPrefix:prefix]) {
            AAHeaderDestroy(header); // metadata is always first; stop at the first payload entry
            break;
        }
        int di = AAHeaderGetKeyIndex(header, AA_FIELD_DAT);
        uint64_t size = 0, offset = 0;
        if (di >= 0 && AAHeaderGetFieldBlob(header, (uint32_t)di, &size, &offset) == 0) {
            if (size > LCBMaxMetaEntryBytes) {
                AAHeaderDestroy(header);
                failure = LCBMakeError(LCBErrorInvalidBackup, @"The backup metadata is too large.");
                break;
            }
            NSMutableData *blob = [NSMutableData dataWithLength:(NSUInteger)size];
            if (size > 0 && AAArchiveStreamReadBlob(decoder, AA_FIELD_DAT, blob.mutableBytes, (size_t)size) < 0) {
                AAHeaderDestroy(header);
                failure = LCBMakeError(LCBErrorInvalidBackup, @"The backup is damaged (metadata).");
                break;
            }
            meta[[entryPath substringFromIndex:prefix.length]] = blob;
        }
        AAHeaderDestroy(header);
    }
    // Stop early: the rest of the stream is not needed here.
    if (decoder) {
        AAArchiveStreamCancel(decoder);
        AAArchiveStreamClose(decoder);
    }
    AAByteStreamCancel(decrypted);
    AAByteStreamClose(decrypted);
    AAByteStreamClose(file);
    AEAContextDestroy(context);

    if (!failure && !meta[@"manifest.plist"]) {
        failure = LCBMakeError(LCBErrorInvalidBackup, @"The backup has no manifest. It was not made by LiveContainerBackupRestore.");
    }
    if (failure) {
        if (error) *error = failure;
        return nil;
    }
    return meta;
}

+ (BOOL)extractArchiveAtPath:(NSString *)path
                    password:(NSString *)password
                 toDirectory:(NSString *)directory
                    progress:(LCBByteProgress)progress
                       error:(NSError **)error {
    AAByteStream file = NULL;
    AEAContext context = NULL;
    AAByteStream decrypted = LCBOpenDecryption(path, password, &file, &context, error);
    if (!decrypted) {
        return NO;
    }
    LCBArchiveJob *job = [LCBArchiveJob new];
    job.progress = progress;
    NSError *failure = nil;

    AAArchiveStream decoder = AADecodeArchiveInputStreamOpen(decrypted, (__bridge void *)job, LCBExtractMessage, 0, 0);
    AAArchiveStream extractor = AAExtractArchiveOutputStreamOpen(directory.fileSystemRepresentation, (__bridge void *)job, LCBExtractMessage,
                                                                 AA_FLAG_IGNORE_EPERM, 0);
    if (!decoder || !extractor) {
        failure = LCBMakeError(LCBErrorGeneric, @"Could not open the archive reader.");
    } else {
        ssize_t n = AAArchiveStreamProcess(decoder, extractor, (__bridge void *)job, LCBExtractMessage, 0, 0);
        if (n < 0) {
            failure = atomic_load(&job->cancelled) ? LCBMakeError(LCBErrorCancelled, @"Restore cancelled.")
                                                   : LCBMakeError(LCBErrorIO, @"Unpacking the backup failed. It may be damaged, or the device is out of space.");
        }
    }
    if (failure && extractor) {
        AAArchiveStreamCancel(extractor);
    }
    // Closing the extractor applies delayed attributes; its result matters.
    if (extractor && AAArchiveStreamClose(extractor) < 0 && !failure) {
        failure = LCBMakeError(LCBErrorIO, @"Finishing the unpacked files failed.");
    }
    if (decoder) AAArchiveStreamClose(decoder);
    AAByteStreamClose(decrypted);
    AAByteStreamClose(file);
    AEAContextDestroy(context);

    if (!failure && job->failedEntries > 0) {
        failure = LCBMakeError(LCBErrorIO, @"%lu files could not be unpacked. Nothing was changed. See the LiveContainerBackupRestore log.",
                               (unsigned long)job->failedEntries);
    }
    if (failure) {
        if (error) *error = failure;
        return NO;
    }
    if (job->unsafeEntries > 0) {
        LCBLog(@"restore: %lu unexpected entries were skipped", (unsigned long)job->unsafeEntries);
    }
    LCBReport(job, job->completed, YES);
    return YES;
}

@end
