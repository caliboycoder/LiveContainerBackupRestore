// LiveContainer's own settings (sort order, multitask, JIT options...). Certificate data and
// per-launch state are never exported or restored, so a fresh install keeps its new certificate.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// YES if `key` is a LiveContainer setting that belongs in a backup.
FOUNDATION_EXPORT BOOL LCBIsRestorableDefaultsKey(NSString *key);

/// Filters a preferences dictionary down to restorable keys with property-list values.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *LCBFilterDefaults(NSDictionary *values);

@interface LCBDefaults : NSObject

/// Reads a preferences plist file and returns the restorable keys.
+ (NSDictionary<NSString *, id> *)restorableValuesInPlistAtPath:(nullable NSString *)path;

/// Writes the restorable keys of `values` into `defaults` and synchronizes. Returns the count.
+ (NSUInteger)applyValues:(nullable NSDictionary *)values toDefaults:(nullable NSUserDefaults *)defaults;

@end

NS_ASSUME_NONNULL_END
