#import "LCBCommon.h"

#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>

NSString *const LCBToolVersion = @LCB_VERSION;
NSString *const LCBFormatName = @"LCBackup";
const NSInteger LCBFormatVersion = 1;
NSString *const LCBWorkFolderName = @"LiveContainerBackupRestore";
NSString *const LCBLegacyWorkFolderName = @"LCBackup";
NSString *const LCBDylibName = @"LiveContainerBackupRestore.dylib";
NSString *const LCBLegacyDylibName = @"LCBackup.dylib";
NSString *const LCBBackupExtension = @"livecontainerbackup";
NSString *const LCBArchiveMetaDir = @"LCBackupMeta";
NSString *const LCBArchiveDocumentsDir = @"Documents";
NSString *const LCBArchiveAppGroupDir = @"LiveContainer";
NSErrorDomain const LCBErrorDomain = @"LiveContainerBackupRestore";

NSError *LCBMakeError(LCBErrorCode code, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    return [NSError errorWithDomain:LCBErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey : message}];
}

NSError *LCBPOSIXError(int errnum, NSString *what) {
    LCBErrorCode code = (errnum == ENOSPC || errnum == EDQUOT) ? LCBErrorNoSpace : LCBErrorIO;
    if (code == LCBErrorNoSpace) {
        return LCBMakeError(code, @"%@: not enough free storage.", what);
    }
    return LCBMakeError(code, @"%@: %s (errno %d)", what, strerror(errnum), errnum);
}

#pragma mark - Logging

static NSString *gLogPath;
static NSLock *gLogLock;
static const unsigned long long LCBLogMaxBytes = 512 * 1024;

void LCBLogSetFile(NSString *path) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      gLogLock = [NSLock new];
    });
    [gLogLock lock];
    gLogPath = [path copy];
    if (gLogPath) {
        [NSFileManager.defaultManager createDirectoryAtPath:gLogPath.stringByDeletingLastPathComponent
                                withIntermediateDirectories:YES
                                                 attributes:nil
                                                      error:nil];
    }
    [gLogLock unlock];
}

NSString *LCBLogFilePath(void) {
    [gLogLock lock];
    NSString *path = gLogPath;
    [gLogLock unlock];
    return path;
}

void LCBLog(NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    NSLog(@"[LiveContainerBackupRestore] %@", message);
    if (!gLogLock) {
        return;
    }
    [gLogLock lock];
    NSString *path = gLogPath;
    if (path) {
        struct stat st;
        if (stat(path.fileSystemRepresentation, &st) == 0 && (unsigned long long)st.st_size > LCBLogMaxBytes) {
            truncate(path.fileSystemRepresentation, 0);
        }
        FILE *f = fopen(path.fileSystemRepresentation, "a");
        if (f) {
            NSDateFormatter *formatter = [NSDateFormatter new];
            formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
            NSString *line = [NSString stringWithFormat:@"%@ %@\n", [formatter stringFromDate:NSDate.date], message];
            fputs(line.UTF8String, f);
            fclose(f);
        }
    }
    [gLogLock unlock];
}

#pragma mark - Helpers

NSString *LCBFormatBytes(uint64_t bytes) {
    return [NSByteCountFormatter stringFromByteCount:(long long)bytes countStyle:NSByteCountFormatterCountStyleFile];
}

BOOL LCBMoveItem(NSString *source, NSString *destination, NSError **error) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *parent = destination.stringByDeletingLastPathComponent;
    if (![fm createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }
    if (rename(source.fileSystemRepresentation, destination.fileSystemRepresentation) == 0) {
        return YES;
    }
    int err = errno;
    if (err != EXDEV) {
        if (error) {
            *error = LCBPOSIXError(err, [NSString stringWithFormat:@"Moving %@", source.lastPathComponent]);
        }
        return NO;
    }
    // Different volumes: copy, then delete the source.
    if (![fm copyItemAtPath:source toPath:destination error:error]) {
        [fm removeItemAtPath:destination error:nil];
        return NO;
    }
    return [fm removeItemAtPath:source error:error];
}

uint64_t LCBAvailableBytes(NSString *path) {
    NSURL *url = [NSURL fileURLWithPath:path];
    NSNumber *value = nil;
    if ([url getResourceValue:&value forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil] && value.longLongValue > 0) {
        return value.unsignedLongLongValue;
    }
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfFileSystemForPath:path error:nil];
    return [attrs[NSFileSystemFreeSize] unsignedLongLongValue];
}
