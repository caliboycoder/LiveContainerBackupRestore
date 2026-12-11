// macOS tests for the updater: release-meta.json validation, and with LCB_TEST_ONLINE=1 a real
// check + install of the latest GitHub release into a temporary "Tweaks" folder.

#import <Foundation/Foundation.h>

#import "LCBCommon.h"
#import "LCBEnvironment.h"
#import "LCBSigning.h"
#import "LCBUpdater.h"

#import <objc/runtime.h>
#include <stdlib.h>

static int gFailures = 0, gChecks = 0;
#define CHECK(cond, ...)                                                                                                                      \
    do {                                                                                                                                      \
        gChecks++;                                                                                                                            \
        if (!(cond)) {                                                                                                                        \
            gFailures++;                                                                                                                      \
            fprintf(stderr, "FAIL %s:%d: %s -- %s\n", __FILE__, __LINE__, #cond, [[NSString stringWithFormat:@"" __VA_ARGS__] UTF8String]); \
        }                                                                                                                                     \
    } while (0)

static NSData *Meta(NSDictionary *overrides, NSDictionary *dylibOverrides) {
    NSMutableDictionary *dylib = [@{@"fileName" : @"LiveContainerBackupRestore.dylib", @"sizeBytes" : @1234, @"sha256" : [@"" stringByPaddingToLength:64 withString:@"a" startingAtIndex:0]} mutableCopy];
    [dylib addEntriesFromDictionary:dylibOverrides];
    NSMutableDictionary *meta = [@{@"schema" : @1, @"releaseTag" : @"release-20270101-0000-abcdef0", @"commit" : @"abcdef0123", @"commitTime" : @1800000000,
                                  @"notes" : @"Fix things", @"assets" : @{@"dylib" : dylib}} mutableCopy];
    [meta addEntriesFromDictionary:overrides];
    for (NSString *key in overrides) {
        if (overrides[key] == NSNull.null) [meta removeObjectForKey:key];
    }
    return [NSJSONSerialization dataWithJSONObject:meta options:0 error:nil];
}

static void TestParse(void) {
    LCBRelease *r = [LCBUpdater releaseFromMetaData:Meta(@{}, @{})];
    CHECK(r != nil);
    CHECK(r.isNewer, @"commit time 1800000000 > build %lld", [LCBUpdater currentCommitTime]);
    CHECK([r.notes isEqualToString:@"Fix things"] && r.sizeBytes == 1234);
    CHECK([LCBRelease releaseWithDictionary:r.dictionaryRepresentation] != nil, @"round trip for the cache");
    CHECK([LCBUpdater releaseFromMetaData:Meta(@{@"commitTime" : @1}, @{})].isNewer == NO);
    CHECK([LCBUpdater releaseFromMetaData:Meta(@{@"releaseTag" : @"../x"}, @{})] == nil);
    CHECK([LCBUpdater releaseFromMetaData:Meta(@{@"releaseTag" : NSNull.null}, @{})] == nil);
    CHECK([LCBUpdater releaseFromMetaData:Meta(@{}, @{@"fileName" : @"evil.sh"})] == nil);
    CHECK([LCBUpdater releaseFromMetaData:Meta(@{}, @{@"fileName" : @"a/b.dylib"})] == nil);
    CHECK([LCBUpdater releaseFromMetaData:Meta(@{}, @{@"sha256" : @"xyz"})] == nil);
    CHECK([LCBUpdater releaseFromMetaData:Meta(@{}, @{@"sizeBytes" : @(1LL << 40)})] == nil);
    CHECK([LCBUpdater releaseFromMetaData:Meta(@{}, @{@"sizeBytes" : @0})] == nil);
    CHECK([LCBUpdater releaseFromMetaData:[@"not json" dataUsingEncoding:NSUTF8StringEncoding]] == nil);
    NSString *upper = [@"" stringByPaddingToLength:64 withString:@"A" startingAtIndex:0];
    CHECK([[LCBUpdater releaseFromMetaData:Meta(@{}, @{@"sha256" : upper})].sha256 isEqualToString:upper.lowercaseString]);
}

static void TestOnline(NSString *root) {
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block LCBRelease *latest = nil;
    __block NSError *fetchError = nil;
    [LCBUpdater fetchLatestWithCompletion:^(LCBRelease *release, NSError *error) {
      latest = release;
      fetchError = error;
      dispatch_semaphore_signal(done);
    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    CHECK(latest != nil, @"fetch: %@", fetchError);
    if (!latest) return;
    printf("latest release: %s (%lld bytes)\n", latest.tag.UTF8String, latest.sizeBytes);

    NSString *home = [root stringByAppendingPathComponent:@"home"];
    NSString *tweaks = [home stringByAppendingPathComponent:@"Documents/Tweaks"];
    [NSFileManager.defaultManager createDirectoryAtPath:tweaks withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *target = [tweaks stringByAppendingPathComponent:@"LiveContainerBackupRestore.dylib"];
    [@"old" writeToFile:target atomically:NO encoding:NSUTF8StringEncoding error:nil];
    LCBEnvironment *env = [[LCBEnvironment alloc] initWithLCHome:home appGroupPath:nil appGroupID:nil teamID:nil lcBundleID:nil lcVersion:nil
                                                      lcDefaults:nil lcSharedDefaults:nil dylibPath:target];
    __block NSError *installError = nil;
    __block double lastProgress = 0;
    [LCBUpdater installRelease:latest
                   environment:env
                      progress:^(double f) {
                        lastProgress = f;
                      }
                    completion:^(LCBActivation result, NSError *error) {
                      installError = error;
                      printf("install result: %ld\n", (long)result);
                      dispatch_semaphore_signal(done);
                    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    CHECK(installError == nil, @"install: %@", installError);
    // On macOS the ad-hoc signed release counts as loadable (no library validation here), so it is
    // installed right away; on iOS LiveContainer's signer changes its size.
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:target error:nil];
    CHECK((int64_t)attrs.fileSize == latest.sizeBytes, @"size %llu", attrs.fileSize);
    CHECK(lastProgress > 0.99, @"progress %f", lastProgress);
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:[tweaks stringByAppendingPathComponent:@"LiveContainerBackupRestore-update.dylib.disabled"]]);
}

static int Run(NSString *command) {
    return system(command.UTF8String);
}

static NSString *Contents(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil] ?: @"";
}

/// Stand-in for LiveContainer's +[LCUtils signFilesWithURLs:completionHandler:] (ad-hoc codesign).
static NSProgress *FakeSign(id self, SEL _cmd, NSArray<NSURL *> *urls, void (^completion)(BOOL, NSError *)) {
    BOOL ok = YES;
    for (NSURL *url in urls) {
        ok &= Run([NSString stringWithFormat:@"codesign -f -s - '%@' >/dev/null 2>&1", url.path]) == 0;
    }
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
      completion(ok, nil);
    });
    return [NSProgress progressWithTotalUnitCount:1];
}

static void TestSigningAndActivation(NSString *root) {
    NSString *dir = [root stringByAppendingPathComponent:@"sign/Documents/Tweaks"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *src = [root stringByAppendingPathComponent:@"sign/x.c"];
    [@"int lcb_marker_new(void) { return 2; }\n" writeToFile:src atomically:NO encoding:NSUTF8StringEncoding error:nil];
    NSString *built = [root stringByAppendingPathComponent:@"sign/new.dylib"];
    CHECK(Run([NSString stringWithFormat:@"clang -arch arm64 -dynamiclib '%@' -o '%@' 2>/dev/null", src, built]) == 0);
    NSString *unsignedCopy = [root stringByAppendingPathComponent:@"sign/unsigned.dylib"];
    [NSFileManager.defaultManager copyItemAtPath:built toPath:unsignedCopy error:nil];
    Run([NSString stringWithFormat:@"codesign --remove-signature '%@'", unsignedCopy]);
    NSString *why = nil;
    CHECK(![LCBSigning isLoadable:unsignedCopy message:&why], @"unsigned file must not be loadable");
    CHECK(why.length > 0);
    CHECK([LCBSigning isLoadable:built message:&why], @"ad-hoc signed file loadable on macOS: %@", why);
    CHECK(![LCBSigning isLoadable:src message:nil], @"not Mach-O");

    NSString *target = [dir stringByAppendingPathComponent:@"LiveContainerBackupRestore.dylib"];
    NSString *pending = [dir stringByAppendingPathComponent:@"LiveContainerBackupRestore-update.dylib.disabled"];
    [@"old" writeToFile:target atomically:NO encoding:NSUTF8StringEncoding error:nil];
    LCBEnvironment *env = [[LCBEnvironment alloc] initWithLCHome:[root stringByAppendingPathComponent:@"sign"] appGroupPath:nil appGroupID:nil
                                                          teamID:nil lcBundleID:nil lcVersion:nil lcDefaults:nil lcSharedDefaults:nil dylibPath:target];
    CHECK([LCBUpdater activatePendingUpdateInEnvironment:env] == LCBActivationNone);

    // Inside a guest app (no signer): an unsigned update waits, the installed dylib stays.
    CHECK(![LCBSigning canSign]);
    [NSFileManager.defaultManager copyItemAtPath:unsignedCopy toPath:pending error:nil];
    CHECK([LCBUpdater activatePendingUpdateInEnvironment:env] == LCBActivationWaitingForSignature);
    CHECK([Contents(target) isEqualToString:@"old"], @"installed dylib untouched while waiting");
    // LiveContainer signs it before the next app launch; the next load activates it.
    Run([NSString stringWithFormat:@"codesign -f -s - '%@' >/dev/null 2>&1", pending]);
    CHECK([LCBUpdater activatePendingUpdateInEnvironment:env] == LCBActivationInstalled);
    CHECK([LCBSigning isLoadable:target message:nil] && ![NSFileManager.defaultManager fileExistsAtPath:pending]);

    // Inside LiveContainer itself: signed on the spot.
    // LiveContainer 3.8.x only has +signFilesWithZSignWithURLs:completionHandler:.
    Class fake = objc_allocateClassPair(NSObject.class, "LCUtils", 0);
    class_addMethod(object_getClass(fake), sel_registerName("signFilesWithZSignWithURLs:completionHandler:"), (IMP)FakeSign, "@@:@@?");
    objc_registerClassPair(fake);
    CHECK([LCBSigning canSign]);
    [@"old" writeToFile:target atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [NSFileManager.defaultManager copyItemAtPath:unsignedCopy toPath:pending error:nil];
    CHECK([LCBUpdater activatePendingUpdateInEnvironment:env] == LCBActivationInstalled, @"ZSign-named signer");
    CHECK([LCBSigning isLoadable:target message:nil]);
    NSArray *leftovers = [[NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:nil]
        filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH '.lcb-sign-'"]];
    CHECK(leftovers.count == 0, @"%@", leftovers);

    // Newer LiveContainer: +signFilesWithURLs:completionHandler:.
    class_addMethod(object_getClass(fake), @selector(signFilesWithURLs:completionHandler:), (IMP)FakeSign, "@@:@@?");
    [@"old" writeToFile:target atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [NSFileManager.defaultManager copyItemAtPath:unsignedCopy toPath:pending error:nil];
    CHECK([LCBUpdater activatePendingUpdateInEnvironment:env] == LCBActivationInstalled, @"newer signer");
    CHECK([LCBSigning isLoadable:target message:nil]);

    // Restored tweaks: unloadable ones are found, including inside folders and .disabled names.
    NSString *restored = [root stringByAppendingPathComponent:@"sign/restored"];
    [NSFileManager.defaultManager createDirectoryAtPath:[restored stringByAppendingPathComponent:@"Demo"] withIntermediateDirectories:YES attributes:nil error:nil];
    [NSFileManager.defaultManager copyItemAtPath:unsignedCopy toPath:[restored stringByAppendingPathComponent:@"Demo/a.dylib"] error:nil];
    [NSFileManager.defaultManager copyItemAtPath:unsignedCopy toPath:[restored stringByAppendingPathComponent:@"b.dylib.disabled"] error:nil];
    [NSFileManager.defaultManager copyItemAtPath:built toPath:[restored stringByAppendingPathComponent:@"ok.dylib"] error:nil];
    [@"x" writeToFile:[restored stringByAppendingPathComponent:@"notes.txt"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    NSArray *found = [LCBSigning unloadableTweaksInFolder:restored];
    CHECK(found.count == 2, @"%@", found);
    CHECK([LCBSigning signFiles:found error:nil]);
    CHECK([LCBSigning unloadableTweaksInFolder:restored].count == 0);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *root = argc > 1 ? @(argv[1]) : @"/tmp/livecontainerbackuprestore-updater-tests";
        [NSFileManager.defaultManager removeItemAtPath:root error:nil];
        [NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
        TestParse();
        if (getenv("LCB_TEST_ONLINE")) TestOnline(root);
        TestSigningAndActivation(root);
        printf("updater: %d checks, %d failures\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
