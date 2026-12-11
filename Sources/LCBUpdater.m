#import "LCBUpdater.h"
#import "LCBCommon.h"
#import "LCBSigning.h"

#import <CommonCrypto/CommonDigest.h>
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <stdio.h>
#include <unistd.h>

#ifndef LCB_COMMIT_TIME
#define LCB_COMMIT_TIME 0
#endif
#ifndef LCB_COMMIT
#define LCB_COMMIT ""
#endif

NSString *const LCBRepository = @"caliboycoder/LiveContainerBackupRestore";

static const int64_t LCBMaxMetaBytes = 64 * 1024;
static const int64_t LCBMaxDylibBytes = 64 * 1024 * 1024;
static NSString *const LCBPendingName = @"LiveContainerBackupRestore-update.dylib.disabled";

// LiveContainer's signer (LiveContainerSwiftUI/Utilities/LCUtils.m), present in the UI process.

static NSError *LCBUpdateError(NSString *message) {
    return LCBMakeError(LCBErrorGeneric, @"%@", message);
}

static BOOL LCBAllowedURL(NSURL *url) {
    NSString *host = url.host.lowercaseString;
    return [url.scheme.lowercaseString isEqualToString:@"https"] && host.length &&
           ([host isEqualToString:@"github.com"] || [host hasSuffix:@".githubusercontent.com"]);
}

static BOOL LCBSafeName(id value) {
    if (![value isKindOfClass:NSString.class] || [value length] == 0 || [value length] > 128 || [value hasPrefix:@"."]) {
        return NO;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    return [value rangeOfCharacterFromSet:allowed.invertedSet].location == NSNotFound;
}

static BOOL LCBHexDigest(id value) {
    if (![value isKindOfClass:NSString.class] || [value length] != 64) return NO;
    NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"];
    return [value rangeOfCharacterFromSet:hex.invertedSet].location == NSNotFound;
}

static NSString *LCBSHA256OfFile(NSString *path, int64_t *size) {
    FILE *f = fopen(path.fileSystemRepresentation, "rb");
    if (!f) return nil;
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    uint8_t buf[1 << 16];
    size_t n;
    int64_t total = 0;
    while ((n = fread(buf, 1, sizeof(buf), f)) > 0) {
        CC_SHA256_Update(&ctx, buf, (CC_LONG)n);
        total += (int64_t)n;
    }
    fclose(f);
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    NSMutableString *hex = [NSMutableString stringWithCapacity:64];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    if (size) *size = total;
    return hex;
}

/// A thin arm64 Mach-O dylib; anything else is refused.
static BOOL LCBIsArm64Dylib(NSString *path) {
    FILE *f = fopen(path.fileSystemRepresentation, "rb");
    if (!f) return NO;
    struct mach_header_64 header;
    size_t n = fread(&header, 1, sizeof(header), f);
    fclose(f);
    return n == sizeof(header) && header.magic == MH_MAGIC_64 && header.cputype == CPU_TYPE_ARM64 && header.filetype == MH_DYLIB;
}

#pragma mark - Release

@implementation LCBRelease

- (BOOL)isNewer {
    return self.commitTime > LCB_COMMIT_TIME;
}

- (NSDictionary *)dictionaryRepresentation {
    return @{
        @"releaseTag" : self.tag,
        @"commit" : self.commit,
        @"commitTime" : @(self.commitTime),
        @"notes" : self.notes ?: @"",
        @"assets" : @{@"dylib" : @{@"fileName" : self.fileName, @"sizeBytes" : @(self.sizeBytes), @"sha256" : self.sha256}},
    };
}

+ (instancetype)releaseWithDictionary:(NSDictionary *)meta {
    if (![meta isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *assets = meta[@"assets"];
    NSDictionary *dylib = [assets isKindOfClass:NSDictionary.class] ? assets[@"dylib"] : nil;
    if (![dylib isKindOfClass:NSDictionary.class]) return nil;
    NSNumber *time = meta[@"commitTime"], *size = dylib[@"sizeBytes"];
    NSString *tag = meta[@"releaseTag"], *commit = meta[@"commit"], *name = dylib[@"fileName"], *digest = dylib[@"sha256"];
    if (![time isKindOfClass:NSNumber.class] || ![size isKindOfClass:NSNumber.class] || !LCBSafeName(tag) || !LCBSafeName(commit) ||
        !LCBSafeName(name) || ![name.pathExtension isEqualToString:@"dylib"]) {
        return nil;
    }
    digest = [digest isKindOfClass:NSString.class] ? digest.lowercaseString : nil;
    if (!LCBHexDigest(digest) || time.longLongValue <= 0 || size.longLongValue <= 0 || size.longLongValue > LCBMaxDylibBytes) {
        return nil;
    }
    LCBRelease *r = [LCBRelease new];
    r.tag = tag;
    r.commit = commit;
    r.commitTime = time.longLongValue;
    r.fileName = name;
    r.sizeBytes = size.longLongValue;
    r.sha256 = digest;
    NSString *notes = [meta[@"notes"] isKindOfClass:NSString.class] ? meta[@"notes"] : @"";
    r.notes = notes.length > 2000 ? [notes substringToIndex:2000] : notes;
    return r;
}

@end

#pragma mark - Network

/// One HTTPS request that only follows redirects within GitHub and caps the size.
@interface LCBDownload : NSObject <NSURLSessionDataDelegate, NSURLSessionDownloadDelegate>
@property(nonatomic) int64_t limit;
@property(nonatomic, strong) NSMutableData *data;
@property(nonatomic, copy) NSString *savedPath;
@property(nonatomic, strong) NSError *failure;
@property(nonatomic, copy) void (^progress)(double);
@property(nonatomic, copy) void (^finish)(LCBDownload *download, NSError *error);
@end

@implementation LCBDownload

- (void)URLSession:(NSURLSession *)session
                          task:(NSURLSessionTask *)task
    willPerformHTTPRedirection:(NSHTTPURLResponse *)response
                    newRequest:(NSURLRequest *)request
             completionHandler:(void (^)(NSURLRequest *))completionHandler {
    if (LCBAllowedURL(request.URL)) {
        completionHandler(request);
        return;
    }
    self.failure = LCBUpdateError(@"The update server redirected to an unexpected address.");
    completionHandler(nil);
    [task cancel];
}

- (void)URLSession:(NSURLSession *)session
              dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveResponse:(NSURLResponse *)response
     completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    completionHandler(response.expectedContentLength > self.limit ? NSURLSessionResponseCancel : NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    if ((int64_t)(self.data.length + data.length) > self.limit) {
        self.failure = LCBUpdateError(@"The update information is larger than expected.");
        [dataTask cancel];
        return;
    }
    [self.data appendData:data];
}

- (void)URLSession:(NSURLSession *)session
                 downloadTask:(NSURLSessionDownloadTask *)downloadTask
                 didWriteData:(int64_t)bytesWritten
            totalBytesWritten:(int64_t)totalBytesWritten
    totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    if (totalBytesWritten > self.limit) {
        self.failure = LCBUpdateError(@"The update is larger than expected.");
        [downloadTask cancel];
        return;
    }
    if (self.progress) self.progress(MIN(1.0, (double)totalBytesWritten / (double)MAX(self.limit, 1)));
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)downloadTask didFinishDownloadingToURL:(NSURL *)location {
    NSHTTPURLResponse *response = (NSHTTPURLResponse *)downloadTask.response;
    if (![response isKindOfClass:NSHTTPURLResponse.class] || response.statusCode != 200) return;
    // The system deletes `location` when this returns.
    NSString *copy = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"LiveContainerBackupRestore-update-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    if ([NSFileManager.defaultManager moveItemAtPath:location.path toPath:copy error:nil]) {
        self.savedPath = copy;
    }
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    NSHTTPURLResponse *response = (NSHTTPURLResponse *)task.response;
    NSError *result = self.failure;
    if (!result && error) {
        result = LCBUpdateError(error.localizedDescription ?: @"Could not reach GitHub.");
    }
    if (!result && (![response isKindOfClass:NSHTTPURLResponse.class] || !LCBAllowedURL(response.URL) || response.statusCode != 200)) {
        result = LCBUpdateError(response.statusCode == 404 ? @"No release with update information was found."
                                                           : [NSString stringWithFormat:@"GitHub answered with status %ld.", (long)response.statusCode]);
    }
    if (!result && [task isKindOfClass:NSURLSessionDownloadTask.class] && !self.savedPath) {
        result = LCBUpdateError(@"The download could not be saved.");
    }
    [session finishTasksAndInvalidate];
    void (^finish)(LCBDownload *, NSError *) = self.finish;
    self.finish = nil;
    if (finish) finish(self, result);
}

@end

static NSURLSession *LCBSession(LCBDownload *delegate) {
    NSURLSessionConfiguration *config = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    config.timeoutIntervalForRequest = 30;
    config.timeoutIntervalForResource = 10 * 60;
    NSOperationQueue *queue = [NSOperationQueue new];
    queue.maxConcurrentOperationCount = 1;
    return [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:queue];
}

#pragma mark - Updater

@implementation LCBUpdater

+ (int64_t)currentCommitTime {
    return LCB_COMMIT_TIME;
}

+ (NSString *)versionText:(NSString *)commit time:(int64_t)time {
    if (time <= 0) return @"Local build";
    NSString *when = [NSDateFormatter localizedStringFromDate:[NSDate dateWithTimeIntervalSince1970:time]
                                                    dateStyle:NSDateFormatterMediumStyle
                                                    timeStyle:NSDateFormatterShortStyle];
    NSString *shortCommit = commit.length > 7 ? [commit substringToIndex:7] : commit;
    return shortCommit.length ? [NSString stringWithFormat:@"%@ · %@", shortCommit, when] : when;
}

+ (NSString *)currentVersionText {
    return [self versionText:@LCB_COMMIT time:LCB_COMMIT_TIME];
}

+ (NSString *)versionTextForRelease:(LCBRelease *)release {
    return [self versionText:release.commit time:release.commitTime];
}

+ (NSURL *)releasesPageURL {
    return [NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/latest", LCBRepository]];
}

+ (LCBRelease *)releaseFromMetaData:(NSData *)data {
    if (!data) return nil;
    return [LCBRelease releaseWithDictionary:[NSJSONSerialization JSONObjectWithData:data options:0 error:nil]];
}

+ (void)fetchLatestWithCompletion:(void (^)(LCBRelease *, NSError *))completion {
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/latest/download/release-meta.json", LCBRepository]];
    LCBDownload *download = [LCBDownload new];
    download.limit = LCBMaxMetaBytes;
    download.data = [NSMutableData data];
    download.finish = ^(LCBDownload *finished, NSError *error) {
      LCBRelease *release = error ? nil : [self releaseFromMetaData:finished.data];
      if (!error && !release) error = LCBUpdateError(@"The release information is invalid.");
      if (release) LCBLog(@"update: latest is %@ (newer: %d)", release.tag, release.isNewer);
      completion(release, error);
    };
    [[LCBSession(download) dataTaskWithURL:url] resume];
}

+ (NSString *)replaceablePathInEnvironment:(LCBEnvironment *)environment {
    NSString *path = environment.dylibPath.stringByResolvingSymlinksInPath;
    if (![path.pathExtension isEqualToString:@"dylib"]) return nil;
    for (NSString *part in path.pathComponents) {
        if ([part.pathExtension isEqualToString:@"app"] || [part.pathExtension isEqualToString:@"framework"]) {
            return nil; // sealed by a bundle signature
        }
    }
    NSString *folder = path.stringByDeletingLastPathComponent;
    if (access(folder.fileSystemRepresentation, W_OK) != 0 || access(path.fileSystemRepresentation, W_OK) != 0) return nil;
    return path;
}

static BOOL gInstalledPendingRestart;

+ (BOOL)installedPendingRestart {
    return gInstalledPendingRestart;
}

+ (NSString *)pendingPathForTarget:(NSString *)target {
    return [target.stringByDeletingLastPathComponent stringByAppendingPathComponent:LCBPendingName];
}

+ (LCBActivation)activatePendingAt:(NSString *)pending target:(NSString *)target error:(NSError **)error {
    NSError *signError = nil;
    if ([LCBSigning canSign]) {
        if (![LCBSigning makeLoadable:pending error:&signError]) {
            if (error) *error = signError;
            return LCBActivationFailed;
        }
    } else if (![LCBSigning isLoadable:pending message:nil]) {
        LCBLog(@"update: no signer in this process; waiting for LiveContainer to sign the update");
        // Inside a guest app LiveContainer's signer is not loaded. LiveContainer signs this file
        // (a ".dylib.disabled" name) before it launches the next app; it is activated then.
        return LCBActivationWaitingForSignature;
    }
    if (!LCBIsArm64Dylib(pending)) {
        [NSFileManager.defaultManager removeItemAtPath:pending error:nil];
        if (error) *error = LCBUpdateError(@"The downloaded update is not a valid dylib. Nothing was changed.");
        return LCBActivationFailed;
    }
    if (rename(pending.fileSystemRepresentation, target.fileSystemRepresentation) != 0) {
        if (error) *error = LCBUpdateError(@"Could not replace the installed dylib. Nothing was changed.");
        return LCBActivationFailed;
    }
    gInstalledPendingRestart = YES;
    LCBLog(@"update: activated the new dylib (%@); it runs after LiveContainer restarts", target.lastPathComponent);
    return LCBActivationInstalled;
}

+ (LCBActivation)activatePendingUpdateInEnvironment:(LCBEnvironment *)environment {
    NSString *target = [self replaceablePathInEnvironment:environment];
    if (!target) return LCBActivationNone;
    NSString *pending = [self pendingPathForTarget:target];
    if (![NSFileManager.defaultManager fileExistsAtPath:pending]) return LCBActivationNone;
    NSError *error = nil;
    LCBActivation result = [self activatePendingAt:pending target:target error:&error];
    if (result == LCBActivationFailed) {
        LCBLog(@"update: pending update not activated: %@", error.localizedDescription);
    }
    return result;
}

+ (void)installRelease:(LCBRelease *)release
           environment:(LCBEnvironment *)environment
              progress:(void (^)(double))progress
            completion:(void (^)(LCBActivation, NSError *))completion {
    NSString *target = [self replaceablePathInEnvironment:environment];
    if (!target) {
        completion(LCBActivationFailed, LCBUpdateError(@"This copy cannot update itself. Download the new dylib from the release page."));
        return;
    }
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"https://github.com/%@/releases/download/%@/%@", LCBRepository, release.tag, release.fileName]];
    LCBDownload *download = [LCBDownload new];
    download.limit = release.sizeBytes;
    download.progress = progress;
    download.finish = ^(LCBDownload *finished, NSError *error) {
      NSFileManager *fm = NSFileManager.defaultManager;
      NSString *file = finished.savedPath;
      if (error) {
          if (file) [fm removeItemAtPath:file error:nil];
          completion(LCBActivationFailed, error);
          return;
      }
      int64_t size = 0;
      NSString *digest = LCBSHA256OfFile(file, &size);
      if (size != release.sizeBytes || ![digest isEqualToString:release.sha256] || !LCBIsArm64Dylib(file)) {
          [fm removeItemAtPath:file error:nil];
          completion(LCBActivationFailed, LCBUpdateError(@"The download did not match the release. Nothing was changed."));
          return;
      }
      // The new file waits next to the installed one under a ".dylib.disabled" name: TweakLoader
      // never loads it, but LiveContainer's signTweaks does sign it. The installed dylib is only
      // replaced once the new one is signed and the kernel accepts it, so a broken
      // "code signature invalid" state never happens.
      NSString *pending = [self pendingPathForTarget:target];
      [fm removeItemAtPath:pending error:nil];
      NSError *copyError = nil;
      BOOL copied = [fm copyItemAtPath:file toPath:pending error:&copyError];
      [fm removeItemAtPath:file error:nil];
      NSString *check = copied ? LCBSHA256OfFile(pending, &size) : nil;
      if (!copied || size != release.sizeBytes || ![check isEqualToString:release.sha256]) {
          [fm removeItemAtPath:pending error:nil];
          completion(LCBActivationFailed, copyError ?: LCBUpdateError(@"The update could not be saved. Nothing was changed."));
          return;
      }
      NSError *activationError = nil;
      LCBActivation result = [self activatePendingAt:pending target:target error:&activationError];
      if (result == LCBActivationFailed) {
          [fm removeItemAtPath:pending error:nil];
      }
      LCBLog(@"update: %@ -> %ld", release.tag, (long)result);
      completion(result, activationError);
    };
    [[LCBSession(download) downloadTaskWithURL:url] resume];
}

@end
