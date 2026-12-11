// LiveContainerBackupRestore: full backup and restore for LiveContainer.
// Shared definitions used by every module (Foundation only, so the core builds on macOS for tests).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifndef LCB_VERSION
#define LCB_VERSION "dev"
#endif

/// Version string baked in at build time (Makefile passes -DLCB_VERSION="...").
FOUNDATION_EXPORT NSString *const LCBToolVersion;

/// Format identifier and version stored in every manifest.
/// Kept as "LCBackup" (with LCBackupMeta and the "LCBackup-v1:" password prefix) so backups made
/// before the rename stay readable.
FOUNDATION_EXPORT NSString *const LCBFormatName;
FOUNDATION_EXPORT const NSInteger LCBFormatVersion;

/// Name of the work folder inside LiveContainer's Documents. It is never backed up or replaced.
FOUNDATION_EXPORT NSString *const LCBWorkFolderName;
/// Work folder name used before the project was renamed ("LCBackup"); migrated on load.
FOUNDATION_EXPORT NSString *const LCBLegacyWorkFolderName;
/// File name of the dylib, and the name used before the rename.
FOUNDATION_EXPORT NSString *const LCBDylibName;
FOUNDATION_EXPORT NSString *const LCBLegacyDylibName;
/// Extension of new backup files. Older backups used "lcbackup"; any file can be restored.
FOUNDATION_EXPORT NSString *const LCBBackupExtension;

/// Top-level names inside a backup archive.
FOUNDATION_EXPORT NSString *const LCBArchiveMetaDir;      // "LCBackupMeta"
FOUNDATION_EXPORT NSString *const LCBArchiveDocumentsDir; // "Documents"
FOUNDATION_EXPORT NSString *const LCBArchiveAppGroupDir;  // "LiveContainer"

FOUNDATION_EXPORT NSErrorDomain const LCBErrorDomain;

typedef NS_ERROR_ENUM(LCBErrorDomain, LCBErrorCode){
    LCBErrorGeneric = 1,
    LCBErrorCancelled = 2,
    LCBErrorWrongPassword = 3,
    LCBErrorInvalidBackup = 4,
    LCBErrorNoSpace = 5,
    LCBErrorIO = 6,
    LCBErrorUnsupported = 7,
};

/// Creates an NSError in LCBErrorDomain with a formatted, user-readable description.
FOUNDATION_EXPORT NSError *LCBMakeError(LCBErrorCode code, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);

/// Creates an NSError for a failed POSIX call, including strerror(errnum).
FOUNDATION_EXPORT NSError *LCBPOSIXError(int errnum, NSString *what);

/// Logs to the system log and, once LCBLogSetFile() was called, appends to a capped log file.
FOUNDATION_EXPORT void LCBLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);

/// Sets the log file path (created if missing). The file is truncated when it exceeds 512 KB.
FOUNDATION_EXPORT void LCBLogSetFile(NSString *_Nullable path);

/// Path of the current log file, or nil.
FOUNDATION_EXPORT NSString *_Nullable LCBLogFilePath(void);

/// "1.4 GB" style byte count.
FOUNDATION_EXPORT NSString *LCBFormatBytes(uint64_t bytes);

/// Moves an item, falling back to copy + delete when rename() fails with EXDEV.
/// The destination must not exist. Parent folders of the destination are created.
FOUNDATION_EXPORT BOOL LCBMoveItem(NSString *source, NSString *destination, NSError **error);

/// Bytes available for important usage on the volume holding `path` (0 if unknown).
FOUNDATION_EXPORT uint64_t LCBAvailableBytes(NSString *path);

NS_ASSUME_NONNULL_END
