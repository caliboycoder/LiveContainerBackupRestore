#import "LCBEnvironment.h"
#import "LCBCommon.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

// Methods implemented by LiveContainer's main executable (LCBootstrap.m, LCSharedUtils.m).
// They are only called after respondsToSelector: checks.
@interface NSUserDefaults (LCBLiveContainer)
+ (NSUserDefaults *)lcUserDefaults;
+ (NSUserDefaults *)lcSharedDefaults;
+ (NSString *)lcAppGroupPath;
+ (NSBundle *)lcMainBundle;
+ (NSDictionary *)guestAppInfo;
+ (bool)isLiveProcess;
@end

@interface NSObject (LCBLCSharedUtils)
+ (NSString *)teamIdentifier;
+ (NSString *)appGroupID;
+ (NSURL *)appGroupPath;
@end

static NSString *LCBDylibPath(void) {
    Dl_info info;
    if (dladdr((const void *)&LCBDylibPath, &info) && info.dli_fname) {
        return [NSFileManager.defaultManager stringWithFileSystemRepresentation:info.dli_fname length:strlen(info.dli_fname)];
    }
    return nil;
}

@implementation LCBEnvironment {
    BOOL _isLiveProcess;
    BOOL _isLiveContainerUI;
    NSString *_hostName;
}

- (instancetype)initWithLCHome:(NSString *)lcHome
                  appGroupPath:(NSString *)appGroupPath
                    appGroupID:(NSString *)appGroupID
                        teamID:(NSString *)teamID
                    lcBundleID:(NSString *)lcBundleID
                     lcVersion:(NSString *)lcVersion
                    lcDefaults:(NSUserDefaults *)lcDefaults
              lcSharedDefaults:(NSUserDefaults *)lcSharedDefaults
                     dylibPath:(NSString *)dylibPath {
    if ((self = [super init])) {
        _lcHome = [lcHome.stringByStandardizingPath copy];
        _documentsPath = [_lcHome stringByAppendingPathComponent:@"Documents"];
        _appGroupPath = [appGroupPath.stringByStandardizingPath copy];
        _appGroupID = [appGroupID copy];
        _teamID = [teamID copy];
        _lcBundleID = [lcBundleID copy];
        _lcVersion = [lcVersion copy];
        _lcDefaults = lcDefaults;
        _lcSharedDefaults = lcSharedDefaults;
        _dylibPath = [dylibPath copy];
        _hostName = @"LiveContainer";
        _isLiveContainerUI = YES;
    }
    return self;
}

+ (instancetype)current {
    Class nud = NSUserDefaults.class;
    Class sharedUtils = NSClassFromString(@"LCSharedUtils");

    const char *lcHomeC = getenv("LC_HOME_PATH");
    NSString *lcHome = lcHomeC ? @(lcHomeC) : NSHomeDirectory();

    NSString *appGroupPath = nil;
    if ([nud respondsToSelector:@selector(lcAppGroupPath)]) {
        appGroupPath = [nud lcAppGroupPath];
    }
    if (appGroupPath.length == 0 && [sharedUtils respondsToSelector:@selector(appGroupPath)]) {
        appGroupPath = [[sharedUtils appGroupPath] path];
    }
    NSString *appGroupID = [sharedUtils respondsToSelector:@selector(appGroupID)] ? [sharedUtils appGroupID] : nil;
    if ([appGroupID isEqualToString:@"Unknown"]) {
        appGroupID = nil;
    }
    NSString *teamID = [sharedUtils respondsToSelector:@selector(teamIdentifier)] ? [sharedUtils teamIdentifier] : nil;

    NSBundle *lcBundle = [nud respondsToSelector:@selector(lcMainBundle)] ? [nud lcMainBundle] : nil;
    if (!lcBundle) {
        lcBundle = NSBundle.mainBundle;
    }
    NSUserDefaults *lcDefaults = [nud respondsToSelector:@selector(lcUserDefaults)] ? [nud lcUserDefaults] : nil;
    NSUserDefaults *lcShared = [nud respondsToSelector:@selector(lcSharedDefaults)] ? [nud lcSharedDefaults] : nil;

    LCBEnvironment *env = [[self alloc] initWithLCHome:lcHome
                                          appGroupPath:appGroupPath.length ? appGroupPath : nil
                                            appGroupID:appGroupID
                                                teamID:teamID
                                            lcBundleID:lcBundle.bundleIdentifier
                                             lcVersion:lcBundle.infoDictionary[@"CFBundleShortVersionString"]
                                            lcDefaults:lcDefaults
                                      lcSharedDefaults:lcShared
                                             dylibPath:LCBDylibPath()];

    env->_isLiveProcess = [nud respondsToSelector:@selector(isLiveProcess)] ? (BOOL)[nud isLiveProcess] : NO;
    if (!env->_isLiveProcess) {
        env->_dylibPath = [LCBEnvironment adoptCurrentDylibName:env->_dylibPath];
    }
    NSDictionary *guestInfo = [nud respondsToSelector:@selector(guestAppInfo)] ? [nud guestAppInfo] : nil;
    env->_isLiveContainerUI = !env->_isLiveProcess && guestInfo == nil;
    if (env->_isLiveContainerUI) {
        env->_hostName = @"LiveContainer";
    } else {
        // LiveContainer replaces NSBundle.mainBundle with the guest app's bundle.
        NSDictionary *info = NSBundle.mainBundle.infoDictionary;
        NSString *name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: info[@"CFBundleExecutable"];
        env->_hostName = name.length ? name : @"this app";
    }
    return env;
}

/// Renames an installed "LCBackup.dylib" (name before the project rename) to the current name,
/// unless a file with that name already exists. A loaded dylib can be renamed safely, and its
/// LiveContainer signature stays valid. Returns the path to use from now on.
+ (NSString *)adoptCurrentDylibName:(NSString *)path {
    if (![path.lastPathComponent isEqualToString:LCBLegacyDylibName]) {
        return path;
    }
    NSString *renamed = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:LCBDylibName];
    if ([NSFileManager.defaultManager fileExistsAtPath:renamed]) {
        return path;
    }
    if (rename(path.fileSystemRepresentation, renamed.fileSystemRepresentation) != 0) {
        return path;
    }
    NSLog(@"[LiveContainerBackupRestore] renamed %@ to %@", LCBLegacyDylibName, LCBDylibName);
    return renamed;
}

- (BOOL)isLiveProcess {
    return _isLiveProcess;
}

- (BOOL)isLiveContainerUI {
    return _isLiveContainerUI;
}

- (NSString *)hostName {
    return _hostName;
}

- (NSString *)workPath {
    return [self.documentsPath stringByAppendingPathComponent:LCBWorkFolderName];
}

- (NSString *)appGroupLiveContainerPath {
    return self.appGroupPath ? [self.appGroupPath stringByAppendingPathComponent:@"LiveContainer"] : nil;
}

- (NSString *)privatePreferencesPath {
    if (!self.lcBundleID) {
        return nil;
    }
    NSString *name = [self.lcBundleID stringByAppendingPathExtension:@"plist"];
    return [[self.lcHome stringByAppendingPathComponent:@"Library/Preferences"] stringByAppendingPathComponent:name];
}

- (NSString *)sharedPreferencesPath {
    if (!self.appGroupPath || !self.appGroupID) {
        return nil;
    }
    NSString *name = [self.appGroupID stringByAppendingPathExtension:@"plist"];
    return [[self.appGroupPath stringByAppendingPathComponent:@"Library/Preferences"] stringByAppendingPathComponent:name];
}

@end
