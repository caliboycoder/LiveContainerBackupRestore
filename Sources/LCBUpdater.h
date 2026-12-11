// One-tap updates from GitHub releases. Every release carries release-meta.json (tag, commit
// time, SHA-256, size). A release is newer when its commit time is later than this build's.
// The download is verified, staged next to the installed dylib and renamed over it. Inside the
// LiveContainer UI it is also signed with LiveContainer's own signer, so it loads on the next start.

#import <Foundation/Foundation.h>

#import "LCBEnvironment.h"

NS_ASSUME_NONNULL_BEGIN

/// "owner/name" of the GitHub repository releases come from.
FOUNDATION_EXPORT NSString *const LCBRepository;

@interface LCBRelease : NSObject
@property(nonatomic, copy) NSString *tag;
@property(nonatomic, copy) NSString *commit;
@property(nonatomic) int64_t commitTime;
@property(nonatomic, copy) NSString *notes;
@property(nonatomic, copy) NSString *fileName;
@property(nonatomic) int64_t sizeBytes;
@property(nonatomic, copy) NSString *sha256;
/// YES if newer than the running build.
@property(nonatomic, readonly) BOOL isNewer;
- (NSDictionary *)dictionaryRepresentation;
+ (nullable instancetype)releaseWithDictionary:(nullable NSDictionary *)dictionary;
@end

@interface LCBUpdater : NSObject

/// Commit time baked into this build (0 for local builds without git).
+ (int64_t)currentCommitTime;

/// "d79ffeb · Dec 11, 2026 at 18:51" for this build, or "Local build".
+ (NSString *)currentVersionText;

/// The same text for a release.
+ (NSString *)versionTextForRelease:(LCBRelease *)release;

+ (NSURL *)releasesPageURL;

/// Validates release-meta.json. Returns nil for anything malformed or unsafe.
+ (nullable LCBRelease *)releaseFromMetaData:(NSData *)data;

/// Downloads and validates the latest release-meta.json. Completion runs on a background queue.
+ (void)fetchLatestWithCompletion:(void (^)(LCBRelease *_Nullable release, NSError *_Nullable error))completion;

/// Path of the loaded dylib if it is a loose file in a writable folder, else nil.
+ (nullable NSString *)replaceablePathInEnvironment:(LCBEnvironment *)environment;

/// Downloads, verifies and installs `release` over the running dylib. `signedNow` is YES when
/// LiveContainer's signer was available and signed the new file. Completion runs on a
/// background queue.
+ (void)installRelease:(LCBRelease *)release
           environment:(LCBEnvironment *)environment
              progress:(nullable void (^)(double fraction))progress
            completion:(void (^)(BOOL signedNow, NSError *_Nullable error))completion;

@end

NS_ASSUME_NONNULL_END
