// Puts an unpacked backup in place. The backup is first unpacked into a staging folder; then each
// top-level folder (Documents/Applications, Documents/Data, Documents/Tweaks, app group
// LiveContainer/...) is swapped with rename(), which is instant on APFS. Every step is recorded in
// a journal so an interrupted swap can be undone on the next launch.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCBSwapStep : NSObject
/// Live location, e.g. .../Documents/Applications
@property(nonatomic, copy) NSString *target;
/// Unpacked copy from the backup.
@property(nonatomic, copy) NSString *staged;
/// Where the current data is moved before the staged copy takes its place.
@property(nonatomic, copy) NSString *previous;
/// 0 = nothing done, 1 = current data moved to `previous`, 2 = staged copy in place.
@property(nonatomic) NSInteger state;
/// YES if `target` existed before the swap.
@property(nonatomic) BOOL hadOriginal;
@end

@interface LCBRestoreEngine : NSObject

/// Builds the swap steps for an unpacked backup in `staging` (containing Documents/ and
/// LiveContainer/). Documents/SideStore is skipped unless `restoreSideStore`.
+ (NSArray<LCBSwapStep *> *)planWithStaging:(NSString *)staging
                              documentsPath:(NSString *)documentsPath
                        appGroupLiveContainer:(nullable NSString *)appGroupLiveContainer
                                previousDir:(NSString *)previousDir
                           restoreSideStore:(BOOL)restoreSideStore
                                   warnings:(nullable NSMutableArray<NSString *> *)warnings;

/// Runs the steps, writing `journalPath` before every change. On failure the completed steps are
/// undone and NO is returned. On success the journal is deleted.
+ (BOOL)executeSteps:(NSArray<LCBSwapStep *> *)steps journalPath:(NSString *)journalPath error:(NSError **)error;

/// Test hook: stop (as if the process died) after `count` steps, leaving the journal behind.
/// Pass -1 to disable.
+ (void)setSimulatedCrashAfterSteps:(NSInteger)count;

/// If an interrupted swap left a journal, undoes it. Returns YES if something was rolled back.
+ (BOOL)rollBackInterruptedRestoreWithJournal:(NSString *)journalPath error:(NSError **)error;

/// Copies the running LiveContainerBackupRestore dylib into the same place in the staged Tweaks folder, so the tool
/// stays installed after the restore. Does nothing if the dylib is not inside a Tweaks folder.
+ (BOOL)preserveDylib:(nullable NSString *)dylibPath
        documentsPath:(NSString *)documentsPath
appGroupLiveContainer:(nullable NSString *)appGroupLiveContainer
              staging:(NSString *)staging
                error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
