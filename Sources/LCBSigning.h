// Code signatures of tweak files. iOS only maps a dylib into LiveContainer when it is signed with
// LiveContainer's own certificate (library validation). LiveContainer re-signs tweaks before it
// launches an app, but not before it loads tweaks into itself, so this module checks and signs
// files the tool writes (updates, restored tweaks) before they are put in place.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCBSigning : NSObject

/// YES if the kernel would let this process load `path` (same check LiveContainer uses:
/// F_ADDFILESIGS_RETURN + F_CHECK_LV on the arm64 slice). `message` receives the kernel's reason.
+ (BOOL)isLoadable:(NSString *)path message:(NSString *_Nullable *_Nullable)message;

/// YES when LiveContainer's signer and certificate are available in this process (LiveContainer
/// itself with "Load Tweaks to LiveContainer Itself"; not inside guest apps).
+ (BOOL)canSign;

/// Signs the files with LiveContainer's certificate. Blocks until done (call off the main thread).
+ (BOOL)signFiles:(NSArray<NSString *> *)paths error:(NSError **)error;

/// Signs `path` unless it is already loadable, then checks it again.
+ (BOOL)makeLoadable:(NSString *)path error:(NSError **)error;

/// Every .dylib and .framework executable below `folder` (recursively) that is not loadable.
+ (NSArray<NSString *> *)unloadableTweaksInFolder:(NSString *)folder;

@end

NS_ASSUME_NONNULL_END
