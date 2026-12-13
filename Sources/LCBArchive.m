#import "LCBArchive.h"
#import "LCBCommon.h"

#include <AppleArchive/AppleArchive.h>
#include <AppleArchive/AppleEncryptedArchive.h>
#include <errno.h>
#include <fcntl.h>
#include <fts.h>
#include <sys/stat.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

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
    // What the archive says should end up on disk (entries that are extracted).
    uint64_t expectedFiles;
    uint64_t expectedBytes;
    uint64_t expectedLinks;
    uint64_t expectedDirs;
    NSUInteger loggedFailures;
    NSUInteger skippedSpecial;
    NSString *firstFailure;
    // Folder the current source tree is archived from (paths in callbacks are relative to it).
    NSString *baseDir;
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
        if (decision == LCBPathExclude) return 1;
        // Sockets, pipes and device nodes are runtime objects (an app's IPC endpoints). They hold
        // no data and Apple Archive cannot recreate them, so they are left out.
        struct stat st;
        NSString *full = [job->baseDir stringByAppendingPathComponent:LCBPathString(path)];
        if (job->baseDir && lstat(full.fileSystemRepresentation, &st) == 0 && !S_ISREG(st.st_mode) && !S_ISDIR(st.st_mode) &&
            !S_ISLNK(st.st_mode)) {
            job->skippedSpecial++;
            LCBLog(@"backup: skipped special file %s (not a file, folder or link)", path);
            return 1;
        }
        return 0;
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
            uint64_t type = 0;
            int ti = AAHeaderGetKeyIndex(header, AA_FIELD_TYP);
            if (ti >= 0) AAHeaderGetFieldUInt(header, (uint32_t)ti, &type);
            if (type != AA_ENTRY_TYPE_REG && type != AA_ENTRY_TYPE_DIR && type != AA_ENTRY_TYPE_LNK) {
                // Socket, pipe or device node (older backups contain them): nothing to restore,
                // and the app re-creates it when it runs.
                job->skippedSpecial++;
                LCBLog(@"restore: skipped special entry %@ (type %c)", p, (char)type);
                return 1;
            }
            int i = AAHeaderGetKeyIndex(header, AA_FIELD_DAT);
            uint64_t size = 0, offset = 0;
            if (i >= 0 && AAHeaderGetFieldBlob(header, (uint32_t)i, &size, &offset) == 0) {
                job->completed += size;
            }
            if (type == AA_ENTRY_TYPE_REG) {
                job->expectedFiles++;
                job->expectedBytes += size;
            } else if (type == AA_ENTRY_TYPE_LNK) {
                job->expectedLinks++;
            } else if (type == AA_ENTRY_TYPE_DIR) {
                job->expectedDirs++;
            }
        }
        return LCBReport(job, job->completed, NO);
    }
    case AA_ENTRY_MESSAGE_EXTRACT_ATTRIBUTES: {
        // The owner always keeps read/write access, so the swap and later cleanup never hit a
        // read-only file or folder.
        AAEntryAttributes *attrs = (AAEntryAttributes *)data;
        if (attrs && attrs->MOD) attrs->mod |= 0600;
        return 0;
    }
    case AA_ENTRY_MESSAGE_EXTRACT_FAIL:
        job->failedEntries++;
        if (!job->firstFailure) job->firstFailure = LCBPathString(path);
        if (job->loggedFailures++ < 50) LCBLog(@"restore: failed to extract %s (errno %d: %s)", path, errno, strerror(errno));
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

/// Walks the unpacked tree and checks it against what the archive announced: the same number of
/// regular files with the same total size, and the same number of symlinks and folders.
static BOOL LCBVerifyExtraction(LCBArchiveJob *job, NSString *directory, NSString **summary) {
    uint64_t files = 0, bytes = 0, links = 0, dirs = 0;
    char *const roots[] = {(char *)directory.fileSystemRepresentation, NULL};
    FTS *fts = fts_open(roots, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    if (!fts) {
        if (summary) *summary = @"cannot read the unpacked folder";
        return NO;
    }
    FTSENT *e;
    while ((e = fts_read(fts))) {
        if (e->fts_level == 0) continue; // the staging folder itself
        switch (e->fts_info) {
        case FTS_F:
            files++;
            bytes += e->fts_statp ? (uint64_t)e->fts_statp->st_size : 0;
            break;
        case FTS_SL:
        case FTS_SLNONE:
            links++;
            break;
        case FTS_D:
            dirs++;
            break;
        default:
            break;
        }
    }
    fts_close(fts);
    BOOL ok = files == job->expectedFiles && bytes == job->expectedBytes && links == job->expectedLinks && dirs >= job->expectedDirs;
    if (summary) {
        *summary = [NSString stringWithFormat:@"files %llu/%llu, bytes %llu/%llu, links %llu/%llu, folders %llu/%llu", files, job->expectedFiles, bytes,
                                              job->expectedBytes, links, job->expectedLinks, dirs, job->expectedDirs];
    }
    return ok;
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
            job->baseDir = source.baseDir;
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
    // Plain files only: no automatic clones or sparse files, which only add work at close time.
    AAArchiveStream extractor = AAExtractArchiveOutputStreamOpen(directory.fileSystemRepresentation, (__bridge void *)job, LCBExtractMessage,
                                                                 AA_FLAG_IGNORE_EPERM | AA_FLAG_EXTRACT_NO_AUTO_DEDUP | AA_FLAG_EXTRACT_NO_AUTO_SPARSE, 0);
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
    // Closing the extractor finishes delayed work (folder attributes, some writes). On iOS it can
    // fail without a reason. If every entry finished and the unpacked tree matches the archive
    // exactly, the restore can go on; otherwise it stops and nothing is replaced.
    if (extractor) {
        errno = 0;
        int closeResult = AAArchiveStreamClose(extractor);
        int closeErrno = errno;
#ifdef LCB_TESTING
        if (getenv("LCB_TEST_FAIL_CLOSE")) {
            closeResult = -1;
            if (atoi(getenv("LCB_TEST_FAIL_CLOSE")) == 2) {
                LCBLog(@"test: removing one unpacked file");
                system([NSString stringWithFormat:@"find '%@' -type f -name '*.txt' | head -1 | xargs rm -f", directory].UTF8String);
            }
        }
#endif
        if (closeResult < 0 && !failure) {
            NSString *summary = nil;
            BOOL complete = LCBVerifyExtraction(job, directory, &summary) && job->failedEntries == 0;
            if (job->failedEntries > 0) {
                summary = [NSString stringWithFormat:@"%lu entries failed, first: %@; %@", (unsigned long)job->failedEntries, job->firstFailure, summary];
            }
            LCBLog(@"restore: finishing the unpacked files reported an error (errno %d: %s); check: %@ -> %@", closeErrno, strerror(closeErrno),
                   summary, complete ? @"complete, continuing" : @"incomplete");
            if (!complete) {
                uint64_t freeBytes = LCBAvailableBytes(directory);
                if (closeErrno == ENOSPC || (freeBytes > 0 && freeBytes < 128ull * 1024 * 1024)) {
                    failure = LCBMakeError(LCBErrorNoSpace, @"The iPhone ran out of storage while unpacking (%@ free). Free up space and try again.",
                                           LCBFormatBytes(freeBytes));
                } else {
                    failure = LCBMakeError(LCBErrorIO, @"Finishing the unpacked files failed (%s; %@). Nothing was changed. Please share the log.",
                                           closeErrno ? strerror(closeErrno) : "no reason given", summary ?: @"");
                }
            }
        }
    }
    if (decoder) AAArchiveStreamClose(decoder);
    AAByteStreamClose(decrypted);
    AAByteStreamClose(file);
    AEAContextDestroy(context);

    if (job->skippedSpecial > 0) {
        LCBLog(@"restore: skipped %lu special entries (sockets/pipes)", (unsigned long)job->skippedSpecial);
    }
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
