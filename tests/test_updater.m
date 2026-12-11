// macOS tests for the updater: release-meta.json validation, and with LCB_TEST_ONLINE=1 a real
// check + install of the latest GitHub release into a temporary "Tweaks" folder.

#import <Foundation/Foundation.h>

#import "LCBCommon.h"
#import "LCBEnvironment.h"
#import "LCBUpdater.h"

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
                    completion:^(BOOL signedNow, NSError *error) {
                      installError = error;
                      dispatch_semaphore_signal(done);
                    }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    CHECK(installError == nil, @"install: %@", installError);
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:target error:nil];
    CHECK((int64_t)attrs.fileSize == latest.sizeBytes, @"size %llu", attrs.fileSize);
    CHECK(lastProgress > 0.99, @"progress %f", lastProgress);
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:[tweaks stringByAppendingPathComponent:@".LiveContainerBackupRestore-update.disabled"]]);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *root = argc > 1 ? @(argv[1]) : @"/tmp/livecontainerbackuprestore-updater-tests";
        [NSFileManager.defaultManager removeItemAtPath:root error:nil];
        [NSFileManager.defaultManager createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
        TestParse();
        if (getenv("LCB_TEST_ONLINE")) TestOnline(root);
        printf("updater: %d checks, %d failures\n", gChecks, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
