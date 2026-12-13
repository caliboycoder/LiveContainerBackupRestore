// macOS tests for the Foundation-only core: exclusion rules, settings filter, keychain helpers,
// archive write/read/extract, restore swap, crash rollback and cleanup.
// Run: scripts/test-mac.sh

#import <Foundation/Foundation.h>

#import "LCBArchive.h"
#import "LCBCommon.h"
#import "LCBDefaults.h"
#import "LCBEnvironment.h"
#import "LCBKeychain.h"
#import "LCBOperations.h"
#import "LCBRestoreEngine.h"
#import "LCBScanner.h"

#include <AppleArchive/AppleArchive.h>
#include <AppleArchive/AppleEncryptedArchive.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static int gFailures = 0;
static int gChecks = 0;

#define CHECK(cond, ...)                                                                                                                       \
    do {                                                                                                                                       \
        gChecks++;                                                                                                                             \
        if (!(cond)) {                                                                                                                         \
            gFailures++;                                                                                                                       \
            fprintf(stderr, "FAIL %s:%d: %s -- %s\n", __FILE__, __LINE__, #cond, [[NSString stringWithFormat:@"" __VA_ARGS__] UTF8String]);  \
        }                                                                                                                                      \
    } while (0)

static NSString *gRoot;

static void Write(NSString *path, NSString *text) {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
}

static void WritePlist(NSString *path, id plist) {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] writeToFile:path atomically:NO];
}

static NSString *Read(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
}

static BOOL Exists(NSString *path) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0;
}

static BOOL IsSymlink(NSString *path) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 && S_ISLNK(st.st_mode);
}

static mode_t Mode(NSString *path) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0 ? (st.st_mode & 07777) : 0;
}

#pragma mark - Pure rules

static void TestDecisions(void) {
    CHECK(LCBDecisionForPath(@"Documents", NO) == LCBPathInclude);
    CHECK(LCBDecisionForPath(@"Documents/LiveContainerBackupRestore", NO) == LCBPathExclude);
    CHECK(LCBDecisionForPath(@"Documents/LiveContainerBackupRestore/staging/x", NO) == LCBPathExclude);
    CHECK(LCBDecisionForPath(@"Documents/LCBackup/settings.plist", NO) == LCBPathExclude, @"legacy work folder");
    CHECK(LCBDecisionForPath(@"LiveContainer/containerLock.plist", NO) == LCBPathExclude);
    CHECK(LCBDecisionForPath(@"Documents/containerLock.plist", NO) == LCBPathInclude);
    CHECK(LCBDecisionForPath(@"Documents/Data/Application/U1/tmp", NO) == LCBPathExclude);
    CHECK(LCBDecisionForPath(@"LiveContainer/Data/Application/U1/tmp", YES) == LCBPathExclude);
    CHECK(LCBDecisionForPath(@"Documents/Data/Application/U1/Documents/tmp", NO) == LCBPathInclude);
    CHECK(LCBDecisionForPath(@"Documents/Data/Application/U1/Library/Caches", NO) == LCBPathEmptyFolder);
    CHECK(LCBDecisionForPath(@"Documents/Data/Application/U1/Library/Caches/a/b", NO) == LCBPathExclude);
    CHECK(LCBDecisionForPath(@"Documents/Data/Application/U1/Library/Caches", YES) == LCBPathInclude);
    CHECK(LCBDecisionForPath(@"Documents/Data/Application/U1/Library/Caches/a", YES) == LCBPathInclude);
    CHECK(LCBDecisionForPath(@"Documents/Data/AppGroup/group.x/Library/Caches/z", NO) == LCBPathExclude);
    CHECK(LCBDecisionForPath(@"Documents/Applications/X.app/Library/Caches/z", NO) == LCBPathInclude);
    CHECK(LCBDecisionForPath(@"Documents/Data/Application/U1/Library/Preferences/p.plist", NO) == LCBPathInclude);

    CHECK(LCBIsRestorablePath(@"Documents"));
    CHECK(LCBIsRestorablePath(@"Documents/Applications/X.app/X"));
    CHECK(LCBIsRestorablePath(@"LiveContainer/Data"));
    CHECK(!LCBIsRestorablePath(@"LCBackupMeta/manifest.plist"));
    CHECK(!LCBIsRestorablePath(@"Library/Preferences/x.plist"));
    CHECK(!LCBIsRestorablePath(@"/Documents/x"));
    CHECK(!LCBIsRestorablePath(@"Documents/../../etc"));
    CHECK(!LCBIsRestorablePath(@"Documents//x"));
    CHECK(!LCBIsRestorablePath(@""));
}

static void TestDefaultsFilter(void) {
    NSDictionary *in = @{
        @"LCMultitaskMode" : @1,
        @"LCAppSortType" : @2,
        @"darkModeIcon" : @YES,
        @"LCCertificatePassword" : @"secret",
        @"LCCertificateData" : [NSData dataWithBytes:"x" length:1],
        @"LCLaunchExtensionBundleID" : @"x",
        @"LCBundleID.livecontainer2" : @"x",
        @"LCLoadTweaksToSelf" : @YES,
        @"selected" : @"com.x",
        @"AppleLanguages" : @[ @"en" ],
        @"NSWindowFrame" : @"x",
        @"LCCustomSortOrder" : @[ @"a", @"b" ],
    };
    NSDictionary *out = LCBFilterDefaults(in);
    NSSet *expected = [NSSet setWithArray:@[ @"LCMultitaskMode", @"LCAppSortType", @"darkModeIcon", @"LCCustomSortOrder" ]];
    CHECK([[NSSet setWithArray:out.allKeys] isEqualToSet:expected], @"got %@", out.allKeys);
}

static void TestKeychainHelpers(void) {
    CHECK(LCBIsLiveContainerAccessGroup(@"ABCDE12345.com.kdt.livecontainer.shared"));
    CHECK(LCBIsLiveContainerAccessGroup(@"ABCDE12345.com.kdt.livecontainer.shared.17"));
    CHECK(!LCBIsLiveContainerAccessGroup(@"ABCDE12345.com.kdt.livecontainer.shared.x"));
    CHECK(!LCBIsLiveContainerAccessGroup(@"ABCDE12345.com.kdt.livecontainer.shared."));
    CHECK(!LCBIsLiveContainerAccessGroup(@"ABCDE12345.com.google.photos"));
    CHECK(!LCBIsLiveContainerAccessGroup(@"com.kdt.livecontainer.shared"));
    CHECK(!LCBIsLiveContainerAccessGroup((NSString *)@3));
    CHECK([LCBRewriteAccessGroup(@"OLDTEAM123.com.kdt.livecontainer.shared.5", @"NEWTEAM456") isEqualToString:@"NEWTEAM456.com.kdt.livecontainer.shared.5"]);
    CHECK([LCBRewriteAccessGroup(@"OLDTEAM123.com.kdt.livecontainer.shared", @"") isEqualToString:@"OLDTEAM123.com.kdt.livecontainer.shared"]);
    CHECK([LCBRewriteAccessGroup(@"OLDTEAM123.other", @"NEW") isEqualToString:@"OLDTEAM123.other"]);

    NSDictionary *raw = @{
        @"agrp" : @"OLDTEAM123.com.kdt.livecontainer.shared.3",
        @"acct" : @"user",
        @"svce" : @"svc",
        @"v_Data" : [@"token" dataUsingEncoding:NSUTF8StringEncoding],
        @"cdat" : NSDate.date,
        @"accc" : (__bridge id)CFSTR("pretend-non-plist") /* string here, removed at add time */,
        @"musr" : [NSData data],
        @"weird" : @[ @1 ],
    };
    NSDictionary *clean = LCBSanitizeKeychainItem(raw, @"genp");
    CHECK(clean != nil);
    CHECK([clean[@"class"] isEqualToString:@"genp"]);
    CHECK(clean[@"weird"] == nil && clean[@"musr"] == nil);
    CHECK(LCBSanitizeKeychainItem(@{@"agrp" : @"x"}, @"genp") == nil, @"items without data are skipped");
    CHECK(LCBSanitizeKeychainItem(@{@"v_Data" : [NSData data], @"tkid" : @"com.apple.setoken"}, @"keys") == nil);

    NSDictionary *full = LCBAddAttributesForItem(clean, @"NEWTEAM456", NO);
    CHECK([full[@"agrp"] isEqualToString:@"NEWTEAM456.com.kdt.livecontainer.shared.3"]);
    CHECK(full[@"cdat"] == nil && full[@"accc"] == nil && full[@"class"] != nil);
    NSDictionary *minimal = LCBAddAttributesForItem(clean, @"NEWTEAM456", YES);
    CHECK(minimal[@"acct"] && minimal[@"svce"] && minimal[@"v_Data"] && !minimal[@"cdat"]);
}

#pragma mark - Fake LiveContainer installs

static NSString *gSourceHome, *gSourceGroup, *gTargetHome, *gTargetGroup;

static void BuildSource(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    gSourceHome = [gRoot stringByAppendingPathComponent:@"src/home"];
    gSourceGroup = [gRoot stringByAppendingPathComponent:@"src/group"];
    NSString *docs = [gSourceHome stringByAppendingPathComponent:@"Documents"];
    NSString *app = [docs stringByAppendingPathComponent:@"Applications/Demo.app"];
    WritePlist([app stringByAppendingPathComponent:@"Info.plist"],
               @{@"CFBundleIdentifier" : @"com.demo", @"CFBundleDisplayName" : @"Demo", @"CFBundleShortVersionString" : @"1.2", @"CFBundleExecutable" : @"Demo"});
    WritePlist([app stringByAppendingPathComponent:@"LCAppInfo.plist"],
               @{@"LCDataUUID" : @"U1", @"LCContainers" : @[ @{@"folderName" : @"U1", @"name" : @"Default"}, @{@"folderName" : @"U2"} ]});
    Write([app stringByAppendingPathComponent:@"Demo"], @"binary");
    chmod([app stringByAppendingPathComponent:@"Demo"].fileSystemRepresentation, 0755);
    Write([app stringByAppendingPathComponent:@"Frameworks/F.framework/F"], @"fw");

    NSString *u1 = [docs stringByAppendingPathComponent:@"Data/Application/U1"];
    Write([u1 stringByAppendingPathComponent:@"Library/Preferences/com.demo.plist"], @"prefs");
    Write([u1 stringByAppendingPathComponent:@"Documents/notes.txt"], @"notes");
    NSMutableData *big = [NSMutableData dataWithLength:3 * 1024 * 1024];
    [fm createDirectoryAtPath:[u1 stringByAppendingPathComponent:@"Library/Caches/img"] withIntermediateDirectories:YES attributes:nil error:nil];
    [big writeToFile:[u1 stringByAppendingPathComponent:@"Library/Caches/img/thumb.bin"] atomically:NO];
    symlink("/tmp", [u1 stringByAppendingPathComponent:@"tmp"].fileSystemRepresentation);
    Write([docs stringByAppendingPathComponent:@"Data/Application/U2/Documents/b.txt"], @"second container");
    Write([docs stringByAppendingPathComponent:@"Data/AppGroup/group.demo/shared.txt"], @"group data");
    {
        // Unix socket paths are limited to 104 bytes, so bind a relative name.
        char cwd[PATH_MAX];
        getcwd(cwd, sizeof(cwd));
        chdir([docs stringByAppendingPathComponent:@"Data/AppGroup/group.demo"].fileSystemRepresentation);
        int fd = socket(AF_UNIX, SOCK_STREAM, 0);
        struct sockaddr_un addr = {.sun_family = AF_UNIX};
        strlcpy(addr.sun_path, ".40002", sizeof(addr.sun_path));
        CHECK(bind(fd, (struct sockaddr *)&addr, sizeof(addr)) == 0, @"bind socket");
        close(fd);
        chdir(cwd);
    }
    Write([docs stringByAppendingPathComponent:@"Data/AppGroup/group.demo/Library/Caches/c.bin"], @"cache");

    NSString *tweaks = [docs stringByAppendingPathComponent:@"Tweaks"];
    [fm createDirectoryAtPath:tweaks withIntermediateDirectories:YES attributes:nil error:nil];
    symlink("/nonexistent/LiveContainer.app/Frameworks/TweakLoader.dylib", [tweaks stringByAppendingPathComponent:@"TweakLoader.dylib"].fileSystemRepresentation);
    Write([tweaks stringByAppendingPathComponent:@"LCBackup.dylib"], @"OLD");
    Write([tweaks stringByAppendingPathComponent:@"Demo/x.dylib"], @"tweak");
    Write([docs stringByAppendingPathComponent:@"SideStore/state.txt"], @"old sidestore");
    Write([docs stringByAppendingPathComponent:@"LiveContainerBackupRestore/settings.plist"], @"never backed up");
    Write([docs stringByAppendingPathComponent:@"LCBackup/log.txt"], @"legacy work folder, never backed up");

    WritePlist([gSourceHome stringByAppendingPathComponent:@"Library/Preferences/com.kdt.livecontainer.TEAMA.plist"],
               @{@"LCCertificatePassword" : @"x", @"LCMultitaskMode" : @1, @"LCAppSortType" : @2, @"selected" : @"x", @"darkModeIcon" : @YES});
    WritePlist([gSourceGroup stringByAppendingPathComponent:@"Library/Preferences/group.com.SideStore.SideStore.TEAMA.plist"],
               @{@"LCDockWidth" : @90, @"LCCertificatePassword" : @"x", @"SideStoreThing" : @1});

    NSString *lc = [gSourceGroup stringByAppendingPathComponent:@"LiveContainer"];
    Write([lc stringByAppendingPathComponent:@"containerLock.plist"], @"lock");
    WritePlist([lc stringByAppendingPathComponent:@"Applications/Shared.app/Info.plist"], @{@"CFBundleIdentifier" : @"com.shared", @"CFBundleName" : @"Shared"});
    WritePlist([lc stringByAppendingPathComponent:@"Applications/Shared.app/LCAppInfo.plist"], @{@"LCDataUUID" : @"S1"});
    Write([lc stringByAppendingPathComponent:@"Data/Application/S1/Documents/s.txt"], @"shared app data");
    [fm createDirectoryAtPath:[lc stringByAppendingPathComponent:@"Tweaks"] withIntermediateDirectories:YES attributes:nil error:nil];
}

static void BuildTarget(void) {
    gTargetHome = [gRoot stringByAppendingPathComponent:@"dst/home"];
    gTargetGroup = [gRoot stringByAppendingPathComponent:@"dst/group"];
    NSString *docs = [gTargetHome stringByAppendingPathComponent:@"Documents"];
    WritePlist([docs stringByAppendingPathComponent:@"Applications/Other.app/Info.plist"], @{@"CFBundleIdentifier" : @"com.other"});
    Write([docs stringByAppendingPathComponent:@"Tweaks/LiveContainerBackupRestore.dylib"], @"NEW");
    Write([docs stringByAppendingPathComponent:@"SideStore/new.txt"], @"fresh sidestore");
    Write([docs stringByAppendingPathComponent:@"LiveContainerBackupRestore/settings.plist"], @"target settings");
    [NSFileManager.defaultManager createDirectoryAtPath:gTargetGroup withIntermediateDirectories:YES attributes:nil error:nil];
}

static LCBEnvironment *SourceEnv(void) {
    return [[LCBEnvironment alloc] initWithLCHome:gSourceHome
                                     appGroupPath:gSourceGroup
                                       appGroupID:@"group.com.SideStore.SideStore.TEAMA"
                                           teamID:@"TEAMA"
                                       lcBundleID:@"com.kdt.livecontainer.TEAMA"
                                        lcVersion:@"3.6.0"
                                       lcDefaults:nil
                                 lcSharedDefaults:nil
                                        dylibPath:[gSourceHome stringByAppendingPathComponent:@"Documents/Tweaks/LiveContainerBackupRestore.dylib"]];
}

static NSUserDefaults *gPrivateDefaults, *gSharedDefaults;

static LCBEnvironment *TargetEnv(void) {
    return [[LCBEnvironment alloc] initWithLCHome:gTargetHome
                                     appGroupPath:gTargetGroup
                                       appGroupID:@"group.com.SideStore.SideStore.TEAMB"
                                           teamID:@"TEAMB"
                                       lcBundleID:@"com.kdt.livecontainer.TEAMB"
                                        lcVersion:@"3.6.0"
                                       lcDefaults:gPrivateDefaults
                                 lcSharedDefaults:gSharedDefaults
                                        dylibPath:[gTargetHome stringByAppendingPathComponent:@"Documents/Tweaks/LiveContainerBackupRestore.dylib"]];
}

#pragma mark - End to end

static NSString *gBackupPath;

static void TestBackup(BOOL includeCaches, NSString *name) {
    LCBBackupRequest *req = [LCBBackupRequest new];
    req.destinationPath = [gRoot stringByAppendingPathComponent:name];
    req.password = @"correct horse";
    req.includeCaches = includeCaches;
    req.includeKeychain = NO;
    __block double lastFraction = 0;
    NSError *error = nil;
    LCBBackupResult *result = [LCBOperations backupWithEnvironment:SourceEnv()
                                                           request:req
                                                          progress:^(NSString *phase, double fraction, NSString *detail) {
                                                            if (fraction >= 0) lastFraction = fraction;
                                                          }
                                                         cancelled:nil
                                                             error:&error];
    CHECK(result != nil, @"backup failed: %@", error);
    CHECK(result.appCount == 2, @"apps %lu", (unsigned long)result.appCount);
    CHECK(lastFraction > 0.99, @"progress reached %f", lastFraction);
    if (!includeCaches) {
        CHECK(result.excludedCacheBytes >= 3 * 1024 * 1024, @"cache bytes %llu", result.excludedCacheBytes);
        gBackupPath = req.destinationPath;
    }
}

static void TestInspect(void) {
    NSError *error = nil;
    LCBBackupInfo *bad = [LCBOperations inspectBackupAtPath:gBackupPath password:@"wrong password" error:&error];
    CHECK(bad == nil && error.code == LCBErrorWrongPassword, @"%@", error);

    Write([gRoot stringByAppendingPathComponent:@"notabackup.lcbackup"], @"hello");
    error = nil;
    CHECK([LCBOperations inspectBackupAtPath:[gRoot stringByAppendingPathComponent:@"notabackup.lcbackup"] password:@"whatever1" error:&error] == nil &&
              error.code == LCBErrorInvalidBackup,
          @"%@", error);

    error = nil;
    LCBBackupInfo *info = [LCBOperations inspectBackupAtPath:gBackupPath password:@"correct horse" error:&error];
    CHECK(info != nil, @"%@", error);
    CHECK([info.sourceTeamID isEqualToString:@"TEAMA"]);
    CHECK(info.apps.count == 2);
    LCBAppRecord *demo = info.apps.firstObject;
    CHECK([demo.name isEqualToString:@"Demo"] && [demo.version isEqualToString:@"1.2"] && demo.dataFolders.count == 2, @"%@", demo.dictionaryRepresentation);
    CHECK(demo.bytes > 0 && demo.bytes < 1024 * 1024, @"demo bytes %llu (caches must not count)", demo.bytes);
    CHECK(info.hasSideStoreData);
    CHECK(!info.includesCaches);
    NSDictionary *priv = info.settings[@"private"], *shared = info.settings[@"shared"];
    CHECK([priv[@"LCMultitaskMode"] isEqual:@1] && priv[@"LCCertificatePassword"] == nil && priv[@"selected"] == nil, @"%@", priv);
    CHECK([shared[@"LCDockWidth"] isEqual:@90] && shared[@"SideStoreThing"] == nil && shared[@"LCCertificatePassword"] == nil, @"%@", shared);
}

static void TestRestore(void) {
    gPrivateDefaults = [[NSUserDefaults alloc] initWithSuiteName:@"livecontainerbackuprestore.test.private"];
    gSharedDefaults = [[NSUserDefaults alloc] initWithSuiteName:@"livecontainerbackuprestore.test.shared"];
    [gPrivateDefaults removePersistentDomainForName:@"livecontainerbackuprestore.test.private"];
    [gSharedDefaults removePersistentDomainForName:@"livecontainerbackuprestore.test.shared"];
    BuildTarget();
    LCBEnvironment *env = TargetEnv();
    NSError *error = nil;
    LCBBackupInfo *info = [LCBOperations inspectBackupAtPath:gBackupPath password:@"correct horse" error:&error];
    __block BOOL swapAnnounced = NO;
    LCBRestoreResult *result = [LCBOperations restoreWithEnvironment:env
                                                                info:info
                                                                path:gBackupPath
                                                            password:@"correct horse"
                                                    restoreSideStore:NO
                                                            progress:nil
                                                           cancelled:nil
                                                          beforeSwap:^{
                                                            swapAnnounced = YES;
                                                          }
                                                               error:&error];
    CHECK(result != nil, @"restore failed: %@", error);
    CHECK(swapAnnounced);
    CHECK(result.teamChanged);
    CHECK(result.settingsRestored == 4, @"settings %lu", (unsigned long)result.settingsRestored);

    NSString *docs = env.documentsPath;
    NSString *demoExec = [docs stringByAppendingPathComponent:@"Applications/Demo.app/Demo"];
    CHECK([Read(demoExec) isEqualToString:@"binary"]);
    CHECK(Mode(demoExec) == 0755, @"mode %o", Mode(demoExec));
    CHECK(!Exists([docs stringByAppendingPathComponent:@"Applications/Other.app"]), @"old apps replaced");
    CHECK(Exists([docs stringByAppendingPathComponent:@"LiveContainerBackupRestore/previous/Documents/Applications/Other.app"]), @"old apps kept until cleanup");
    CHECK([Read([docs stringByAppendingPathComponent:@"Data/Application/U1/Documents/notes.txt"]) isEqualToString:@"notes"]);
    CHECK([Read([docs stringByAppendingPathComponent:@"Data/Application/U2/Documents/b.txt"]) isEqualToString:@"second container"]);
    NSString *caches = [docs stringByAppendingPathComponent:@"Data/Application/U1/Library/Caches"];
    CHECK(Exists(caches) && [[NSFileManager.defaultManager contentsOfDirectoryAtPath:caches error:nil] count] == 0, @"caches folder kept empty");
    CHECK(Exists([docs stringByAppendingPathComponent:@"Data/AppGroup/group.demo/Library/Caches"]));
    CHECK(!Exists([docs stringByAppendingPathComponent:@"Data/AppGroup/group.demo/Library/Caches/c.bin"]));
    CHECK([Read([docs stringByAppendingPathComponent:@"Data/AppGroup/group.demo/shared.txt"]) isEqualToString:@"group data"]);
    CHECK(!Exists([docs stringByAppendingPathComponent:@"Data/AppGroup/group.demo/.40002"]), @"sockets are not backed up");
    CHECK(!Exists([docs stringByAppendingPathComponent:@"Data/Application/U1/tmp"]), @"tmp symlink left out");
    CHECK(IsSymlink([docs stringByAppendingPathComponent:@"Tweaks/TweakLoader.dylib"]), @"symlinks stay symlinks");
    CHECK([Read([docs stringByAppendingPathComponent:@"Tweaks/LiveContainerBackupRestore.dylib"]) isEqualToString:@"NEW"], @"running dylib preserved");
    CHECK(!Exists([docs stringByAppendingPathComponent:@"Tweaks/LCBackup.dylib"]), @"old-named copy from the backup removed");
    CHECK(!Exists([docs stringByAppendingPathComponent:@"LCBackup"]), @"legacy work folder never restored");
    CHECK([Read([docs stringByAppendingPathComponent:@"Tweaks/Demo/x.dylib"]) isEqualToString:@"tweak"]);
    CHECK([Read([docs stringByAppendingPathComponent:@"SideStore/new.txt"]) isEqualToString:@"fresh sidestore"], @"SideStore data kept");
    CHECK(!Exists([docs stringByAppendingPathComponent:@"SideStore/state.txt"]));
    CHECK([Read([docs stringByAppendingPathComponent:@"LiveContainerBackupRestore/settings.plist"]) isEqualToString:@"target settings"], @"work folder untouched");
    NSString *lc = [gTargetGroup stringByAppendingPathComponent:@"LiveContainer"];
    CHECK([Read([lc stringByAppendingPathComponent:@"Data/Application/S1/Documents/s.txt"]) isEqualToString:@"shared app data"]);
    CHECK(Exists([lc stringByAppendingPathComponent:@"Applications/Shared.app/Info.plist"]));
    CHECK(!Exists([lc stringByAppendingPathComponent:@"containerLock.plist"]));
    CHECK([[gPrivateDefaults objectForKey:@"LCMultitaskMode"] isEqual:@1] && [gPrivateDefaults boolForKey:@"darkModeIcon"]);
    CHECK([gPrivateDefaults objectForKey:@"LCCertificatePassword"] == nil);
    CHECK([[gSharedDefaults objectForKey:@"LCDockWidth"] isEqual:@90]);

    NSArray *messages = [LCBOperations recoverAndCleanUpWithEnvironment:env];
    CHECK(messages.count == 1 && [messages.firstObject hasPrefix:@"Restore complete: 2 apps"], @"%@", messages);
    CHECK([messages.firstObject containsString:@"different Apple ID"]);
    CHECK(!Exists([docs stringByAppendingPathComponent:@"LiveContainerBackupRestore/previous"]) && !Exists([docs stringByAppendingPathComponent:@"LiveContainerBackupRestore/staging"]));
    CHECK([LCBOperations recoverAndCleanUpWithEnvironment:env].count == 0, @"summary shown once");

    [gPrivateDefaults removePersistentDomainForName:@"livecontainerbackuprestore.test.private"];
    [gSharedDefaults removePersistentDomainForName:@"livecontainerbackuprestore.test.shared"];
}

static void TestCrashRollback(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm removeItemAtPath:[gRoot stringByAppendingPathComponent:@"dst"] error:nil];
    BuildTarget();
    LCBEnvironment *env = TargetEnv();
    NSError *error = nil;
    LCBBackupInfo *info = [LCBOperations inspectBackupAtPath:gBackupPath password:@"correct horse" error:&error];
    [LCBRestoreEngine setSimulatedCrashAfterSteps:2];
    LCBRestoreResult *result = [LCBOperations restoreWithEnvironment:env info:info path:gBackupPath password:@"correct horse" restoreSideStore:YES
                                                            progress:nil cancelled:nil beforeSwap:nil error:&error];
    [LCBRestoreEngine setSimulatedCrashAfterSteps:-1];
    CHECK(result == nil);
    NSString *journal = [env.workPath stringByAppendingPathComponent:@"restore-journal.plist"];
    CHECK(Exists(journal), @"journal left behind like after a crash");
    // Restore swaps Documents children in sorted order: Applications, Data, SideStore, Tweaks.
    CHECK(Exists([env.documentsPath stringByAppendingPathComponent:@"Applications/Demo.app"]), @"first step had happened");

    error = nil;
    CHECK([LCBOperations restoreWithEnvironment:env info:info path:gBackupPath password:@"correct horse" restoreSideStore:NO progress:nil cancelled:nil
                                     beforeSwap:nil error:&error] == nil,
          @"a new restore is refused while a journal exists");

    NSArray *messages = [LCBOperations recoverAndCleanUpWithEnvironment:env];
    CHECK(messages.count == 1 && [messages.firstObject containsString:@"interrupted"], @"%@", messages);
    CHECK(!Exists(journal));
    CHECK(Exists([env.documentsPath stringByAppendingPathComponent:@"Applications/Other.app"]), @"original apps are back");
    CHECK(!Exists([env.documentsPath stringByAppendingPathComponent:@"Applications/Demo.app"]));
    CHECK([Read([env.documentsPath stringByAppendingPathComponent:@"SideStore/new.txt"]) isEqualToString:@"fresh sidestore"]);
    CHECK([Read([env.documentsPath stringByAppendingPathComponent:@"Tweaks/LiveContainerBackupRestore.dylib"]) isEqualToString:@"NEW"]);
    CHECK(!Exists([env.workPath stringByAppendingPathComponent:@"staging"]) && !Exists([env.workPath stringByAppendingPathComponent:@"previous"]));
}

static void TestCloseFailureFallback(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *out = [gRoot stringByAppendingPathComponent:@"closefail/ok"];
    [fm createDirectoryAtPath:out withIntermediateDirectories:YES attributes:nil error:nil];
    setenv("LCB_TEST_FAIL_CLOSE", "1", 1);
    NSError *error = nil;
    BOOL ok = [LCBArchive extractArchiveAtPath:gBackupPath password:@"correct horse" toDirectory:out progress:nil error:&error];
    CHECK(ok, @"a complete extraction continues when close reports an error: %@", error);
    CHECK([Read([out stringByAppendingPathComponent:@"Documents/Data/Application/U1/Documents/notes.txt"]) isEqualToString:@"notes"]);

    NSString *bad = [gRoot stringByAppendingPathComponent:@"closefail/bad"];
    [fm createDirectoryAtPath:bad withIntermediateDirectories:YES attributes:nil error:nil];
    setenv("LCB_TEST_FAIL_CLOSE", "2", 1);
    error = nil;
    ok = [LCBArchive extractArchiveAtPath:gBackupPath password:@"correct horse" toDirectory:bad progress:nil error:&error];
    CHECK(!ok && [error.localizedDescription containsString:@"files"], @"an incomplete extraction stops: %@", error);
    unsetenv("LCB_TEST_FAIL_CLOSE");
}

static void TestMigrationAndNames(void) {
    NSString *home = [gRoot stringByAppendingPathComponent:@"migrate/home"];
    Write([home stringByAppendingPathComponent:@"Documents/LCBackup/settings.plist"], @"old settings");
    LCBEnvironment *env = [[LCBEnvironment alloc] initWithLCHome:home appGroupPath:nil appGroupID:nil teamID:nil lcBundleID:nil lcVersion:nil
                                                      lcDefaults:nil lcSharedDefaults:nil dylibPath:nil];
    [LCBOperations migrateLegacyWorkFolderInEnvironment:env];
    CHECK([Read([env.workPath stringByAppendingPathComponent:@"settings.plist"]) isEqualToString:@"old settings"], @"work folder migrated");
    CHECK(!Exists([home stringByAppendingPathComponent:@"Documents/LCBackup"]));
    Write([home stringByAppendingPathComponent:@"Documents/LCBackup/x"], @"second");
    [LCBOperations migrateLegacyWorkFolderInEnvironment:env];
    CHECK(Exists([home stringByAppendingPathComponent:@"Documents/LCBackup/x"]), @"never overwrites an existing new folder");
    CHECK([[LCBOperations uniqueBackupPathInDirectory:gRoot].pathExtension isEqualToString:@"livecontainerbackup"]);
}

static void TestCancel(void) {
    LCBBackupRequest *req = [LCBBackupRequest new];
    req.destinationPath = [gRoot stringByAppendingPathComponent:@"cancelled.lcbackup"];
    req.password = @"correct horse";
    req.includeCaches = YES;
    __block int calls = 0;
    NSError *error = nil;
    LCBBackupResult *result = [LCBOperations backupWithEnvironment:SourceEnv()
                                                           request:req
                                                          progress:nil
                                                         cancelled:^BOOL {
                                                           // 1: after the scan, 2: before Documents, 3: before LiveContainer
                                                           return ++calls > 2;
                                                         }
                                                             error:&error];
    CHECK(result == nil && error.code == LCBErrorCancelled, @"%@", error);
    CHECK(!Exists(req.destinationPath), @"partial file removed");

    req.password = @"short";
    req.destinationPath = [gRoot stringByAppendingPathComponent:@"short.lcbackup"];
    error = nil;
    CHECK([LCBOperations backupWithEnvironment:SourceEnv() request:req progress:nil cancelled:nil error:&error] == nil, @"short password refused");
}

static void WriteHostileTyped(NSString *path, const char **paths, const char *types, int count);
static void WriteHostile(NSString *path, const char **paths, int count) {
    char types[16];
    for (int i = 0; i < count; i++) types[i] = strcmp(paths[i], "Documents") == 0 ? 'D' : 'F';
    WriteHostileTyped(path, paths, types, count);
}

static void WriteHostileTyped(NSString *path, const char **paths, const char *types, int count) {
    AAByteStream file = AAFileStreamOpenWithPath(path.fileSystemRepresentation, O_CREAT | O_RDWR | O_TRUNC, 0644);
    AEAContext ctx = AEAContextCreateWithProfile(AEA_PROFILE__HKDF_SHA256_AESCTR_HMAC__SCRYPT__NONE);
    NSData *pw = LCBPasswordMaterial(@"correct horse");
    AEAContextSetFieldBlob(ctx, AEA_CONTEXT_FIELD_PASSWORD, AEA_CONTEXT_FIELD_REPRESENTATION_RAW, pw.bytes, pw.length);
    AAByteStream enc = AEAEncryptionOutputStreamOpen(file, ctx, 0, 0);
    AAArchiveStream aa = AAEncodeArchiveOutputStreamOpen(enc, NULL, NULL, 0, 0);
    for (int i = 0; i < count; i++) {
        AAHeader h = AAHeaderCreate();
        BOOL dir = types[i] == 'D';
        BOOL reg = types[i] == 'F';
        AAHeaderSetFieldUInt(h, UINT32_MAX, AA_FIELD_TYP, (uint64_t)types[i]);
        AAHeaderSetFieldString(h, UINT32_MAX, AA_FIELD_PAT, paths[i], strlen(paths[i]));
        AAHeaderSetFieldUInt(h, UINT32_MAX, AA_FIELD_MOD, dir ? 0755 : 0644);
        if (reg) AAHeaderSetFieldBlob(h, UINT32_MAX, AA_FIELD_DAT, 4);
        AAArchiveStreamWriteHeader(aa, h);
        if (reg) AAArchiveStreamWriteBlob(aa, AA_FIELD_DAT, "evil", 4);
        AAHeaderDestroy(h);
    }
    AAArchiveStreamClose(aa);
    AAByteStreamClose(enc);
    AAByteStreamClose(file);
    AEAContextDestroy(ctx);
}

/// Entries outside Documents/ and LiveContainer/ are skipped; a ".." path makes Apple Archive
/// stop the whole extraction (and the restore then changes nothing).
static void TestHostileArchive(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *a = [gRoot stringByAppendingPathComponent:@"hostile-a.lcbackup"];
    const char *pathsA[] = {"Documents", "Documents/ok.txt", "Library/evil.txt", "LCBackupMeta/manifest.plist"};
    WriteHostile(a, pathsA, 4);
    NSString *outA = [gRoot stringByAppendingPathComponent:@"hostile-a/out"];
    [fm createDirectoryAtPath:outA withIntermediateDirectories:YES attributes:nil error:nil];
    NSError *error = nil;
    CHECK([LCBArchive extractArchiveAtPath:a password:@"correct horse" toDirectory:outA progress:nil error:&error], @"%@", error);
    CHECK(Exists([outA stringByAppendingPathComponent:@"Documents/ok.txt"]));
    CHECK(!Exists([outA stringByAppendingPathComponent:@"Library"]));
    CHECK(!Exists([outA stringByAppendingPathComponent:@"LCBackupMeta"]), @"metadata never written to disk");

    NSString *b = [gRoot stringByAppendingPathComponent:@"hostile-b.lcbackup"];
    const char *pathsB[] = {"Documents", "Documents/ok.txt", "../evil.txt"};
    WriteHostile(b, pathsB, 3);
    NSString *outB = [gRoot stringByAppendingPathComponent:@"hostile-b/out"];
    [fm createDirectoryAtPath:outB withIntermediateDirectories:YES attributes:nil error:nil];
    error = nil;
    CHECK(![LCBArchive extractArchiveAtPath:b password:@"correct horse" toDirectory:outB progress:nil error:&error], @"must fail");
    CHECK(!Exists([gRoot stringByAppendingPathComponent:@"hostile-b/evil.txt"]), @"path traversal blocked");

    // Backups made before sockets were excluded contain an 'S' entry; it is skipped.
    NSString *c = [gRoot stringByAppendingPathComponent:@"socket.lcbackup"];
    const char *pathsC[] = {"Documents", "Documents/.40002", "Documents/ok.txt"};
    WriteHostileTyped(c, pathsC, "DSF", 3);
    NSString *outC = [gRoot stringByAppendingPathComponent:@"socket/out"];
    [fm createDirectoryAtPath:outC withIntermediateDirectories:YES attributes:nil error:nil];
    error = nil;
    CHECK([LCBArchive extractArchiveAtPath:c password:@"correct horse" toDirectory:outC progress:nil error:&error], @"socket entry: %@", error);
    CHECK(Exists([outC stringByAppendingPathComponent:@"Documents/ok.txt"]) && !Exists([outC stringByAppendingPathComponent:@"Documents/.40002"]));
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        gRoot = argc > 1 ? @(argv[1]) : @"/tmp/livecontainerbackuprestore-tests";
        [NSFileManager.defaultManager removeItemAtPath:gRoot error:nil];
        [NSFileManager.defaultManager createDirectoryAtPath:gRoot withIntermediateDirectories:YES attributes:nil error:nil];
        LCBLogSetFile([gRoot stringByAppendingPathComponent:@"test.log"]);

        TestDecisions();
        TestDefaultsFilter();
        TestKeychainHelpers();
        BuildSource();
        TestBackup(NO, @"backup.lcbackup");
        TestBackup(YES, @"backup-caches.lcbackup");
        TestInspect();
        TestRestore();
        TestCrashRollback();
        TestCloseFailureFallback();
        TestMigrationAndNames();
        TestCancel();
        TestHostileArchive();

        printf("%d checks, %d failures\n", gChecks, gFailures);
        // Leave the backups for the CLI cross-check in scripts/test-mac.sh.
        return gFailures == 0 ? 0 : 1;
    }
}
