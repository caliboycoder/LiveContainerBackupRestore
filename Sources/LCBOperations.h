// Backup and restore as complete operations (Foundation only; the UI calls these on a background queue).

#import <Foundation/Foundation.h>

#import "LCBEnvironment.h"
#import "LCBScanner.h"

NS_ASSUME_NONNULL_BEGIN

/// `fraction` is 0...1, or a negative value while the amount of work is unknown.
typedef void (^LCBPhaseProgress)(NSString *phase, double fraction, NSString *_Nullable detail);
typedef BOOL (^LCBCancelCheck)(void);

@interface LCBBackupRequest : NSObject
/// Full path of the backup file to create (it must not exist).
@property(nonatomic, copy) NSString *destinationPath;
@property(nonatomic, copy) NSString *password;
@property(nonatomic) BOOL includeCaches;
@property(nonatomic) BOOL includeKeychain;
@end

@interface LCBBackupResult : NSObject
@property(nonatomic, copy) NSString *path;
@property(nonatomic) uint64_t fileBytes;
@property(nonatomic) uint64_t dataBytes;
@property(nonatomic) uint64_t excludedCacheBytes;
@property(nonatomic) NSUInteger appCount;
@property(nonatomic) NSUInteger keychainItems;
@property(nonatomic) NSUInteger keychainSkipped;
@property(nonatomic) NSUInteger keychainGroups;
@end

/// Contents of a backup's LCBackupMeta folder.
@interface LCBBackupInfo : NSObject
@property(nonatomic, copy) NSDictionary *manifest;
@property(nonatomic, copy) NSDictionary *settings;
@property(nonatomic, copy) NSArray<NSDictionary *> *keychainItems;
@property(nonatomic, readonly, nullable) NSDate *createdAt;
@property(nonatomic, readonly) uint64_t dataBytes;
@property(nonatomic, readonly) NSArray<LCBAppRecord *> *apps;
@property(nonatomic, readonly, nullable) NSString *sourceTeamID;
@property(nonatomic, readonly, nullable) NSString *sourceLCVersion;
@property(nonatomic, readonly, nullable) NSString *sourceDevice;
@property(nonatomic, readonly) BOOL hasSideStoreData;
@property(nonatomic, readonly) BOOL includesCaches;
@end

@interface LCBRestoreResult : NSObject
@property(nonatomic) NSUInteger appCount;
@property(nonatomic) NSUInteger keychainAdded;
@property(nonatomic) NSUInteger keychainPresent;
@property(nonatomic) NSUInteger keychainFailed;
@property(nonatomic) NSUInteger settingsRestored;
@property(nonatomic, copy) NSArray<NSString *> *warnings;
@property(nonatomic) BOOL teamChanged;
@end

@interface LCBOperations : NSObject

/// "LiveContainer-2026-12-11-2130.livecontainerbackup" in `directory`, with "-2", "-3"... if taken.
+ (NSString *)uniqueBackupPathInDirectory:(NSString *)directory;

/// Folder trees that make up a backup of `env`.
+ (NSArray<LCBArchiveSource *> *)sourcesForEnvironment:(LCBEnvironment *)env;

/// Installed apps with their sizes (bundle + data, after exclusions).
+ (NSArray<LCBAppRecord *> *)installedAppsInEnvironment:(LCBEnvironment *)env
                                          includeCaches:(BOOL)includeCaches
                                                   scan:(LCBScanResult *_Nullable *_Nullable)scanOut;

+ (nullable LCBBackupResult *)backupWithEnvironment:(LCBEnvironment *)env
                                            request:(LCBBackupRequest *)request
                                           progress:(nullable LCBPhaseProgress)progress
                                          cancelled:(nullable LCBCancelCheck)cancelled
                                              error:(NSError **)error;

/// Checks the password and reads the manifest, settings and keychain of a backup.
+ (nullable LCBBackupInfo *)inspectBackupAtPath:(NSString *)path password:(NSString *)password error:(NSError **)error;

/// Unpacks, imports logins, swaps the data in and restores settings. `beforeSwap` runs right
/// before live folders change; from then on the caller should exit the process as soon as this
/// returns. On failure nothing in LiveContainer has been replaced.
+ (nullable LCBRestoreResult *)restoreWithEnvironment:(LCBEnvironment *)env
                                                 info:(LCBBackupInfo *)info
                                                 path:(NSString *)path
                                             password:(NSString *)password
                                     restoreSideStore:(BOOL)restoreSideStore
                                             progress:(nullable LCBPhaseProgress)progress
                                            cancelled:(nullable LCBCancelCheck)cancelled
                                           beforeSwap:(nullable void (^)(void))beforeSwap
                                                error:(NSError **)error;

/// Renames Documents/LCBackup (the work folder before the project rename) to the current name.
/// Call before reading settings.
+ (void)migrateLegacyWorkFolderInEnvironment:(LCBEnvironment *)env;

/// Run once per launch: undoes an interrupted restore, deletes leftovers of a finished one, and
/// returns messages to show (restore summary, rollback notice).
+ (NSArray<NSString *> *)recoverAndCleanUpWithEnvironment:(LCBEnvironment *)env;

@end

NS_ASSUME_NONNULL_END
