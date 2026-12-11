// Where LiveContainer keeps its data, discovered at runtime from LiveContainer's own classes.
// Guest apps and tweaks run inside the LiveContainer process, so these paths are readable and
// writable from the dylib (see docs/DESIGN.md section 1).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCBEnvironment : NSObject

/// LiveContainer's real data container (LC_HOME_PATH). A guest app's HOME points elsewhere.
@property(nonatomic, readonly, copy) NSString *lcHome;
/// lcHome/Documents: Applications, Data, Tweaks, SideStore.
@property(nonatomic, readonly, copy) NSString *documentsPath;
/// Root of the app group container (group.com.SideStore.SideStore.<TEAMID>), if LiveContainer has one.
@property(nonatomic, readonly, copy, nullable) NSString *appGroupPath;
@property(nonatomic, readonly, copy, nullable) NSString *appGroupID;
/// Apple developer team ID that signed LiveContainer. It changes with the Apple ID.
@property(nonatomic, readonly, copy, nullable) NSString *teamID;
@property(nonatomic, readonly, copy, nullable) NSString *lcBundleID;
@property(nonatomic, readonly, copy, nullable) NSString *lcVersion;
/// YES inside a multitask window (LiveProcess extension). Its sandbox is not LiveContainer's.
@property(nonatomic, readonly) BOOL isLiveProcess;
/// YES when loaded into the LiveContainer UI itself ("Load Tweaks to LiveContainer Itself").
@property(nonatomic, readonly) BOOL isLiveContainerUI;
/// Display name of the guest app hosting the dylib, or "LiveContainer".
@property(nonatomic, readonly, copy) NSString *hostName;
/// LiveContainer's own settings (NSUserDefaults.lcUserDefaults) and app-group settings.
@property(nonatomic, readonly, nullable) NSUserDefaults *lcDefaults;
@property(nonatomic, readonly, nullable) NSUserDefaults *lcSharedDefaults;
/// Absolute path of the loaded LiveContainerBackupRestore dylib, if known.
@property(nonatomic, readonly, copy, nullable) NSString *dylibPath;

/// documentsPath/LiveContainerBackupRestore: settings, log, staging, journal.
@property(nonatomic, readonly) NSString *workPath;
/// appGroupPath/LiveContainer, or nil.
@property(nonatomic, readonly, nullable) NSString *appGroupLiveContainerPath;
/// lcHome/Library/Preferences/<lcBundleID>.plist
@property(nonatomic, readonly, nullable) NSString *privatePreferencesPath;
/// appGroupPath/Library/Preferences/<appGroupID>.plist
@property(nonatomic, readonly, nullable) NSString *sharedPreferencesPath;

/// The environment of the running process.
+ (instancetype)current;

/// Explicit environment, used by the macOS tests.
- (instancetype)initWithLCHome:(NSString *)lcHome
                  appGroupPath:(nullable NSString *)appGroupPath
                    appGroupID:(nullable NSString *)appGroupID
                        teamID:(nullable NSString *)teamID
                    lcBundleID:(nullable NSString *)lcBundleID
                     lcVersion:(nullable NSString *)lcVersion
                    lcDefaults:(nullable NSUserDefaults *)lcDefaults
              lcSharedDefaults:(nullable NSUserDefaults *)lcSharedDefaults
                     dylibPath:(nullable NSString *)dylibPath NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
