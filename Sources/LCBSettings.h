// LiveContainerBackupRestore's own preferences, stored in Documents/LiveContainerBackupRestore/settings.plist (never inside a backup).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCBSettings : NSObject

@property(nonatomic) BOOL includeCaches;          // default NO
@property(nonatomic) BOOL includeKeychain;        // default YES
@property(nonatomic) BOOL showButtonInLiveContainer; // default YES
@property(nonatomic) BOOL showButtonInApps;       // default NO
@property(nonatomic, copy, nullable) NSData *destinationBookmark;
@property(nonatomic, copy, nullable) NSString *destinationName;
@property(nonatomic, copy, nullable) NSDate *lastBackupDate;
@property(nonatomic, copy, nullable) NSString *lastBackupName;
@property(nonatomic) uint64_t lastBackupBytes;
/// Last update check (time and the release found, as release-meta dictionary).
@property(nonatomic, copy, nullable) NSDate *lastUpdateCheck;
@property(nonatomic, copy, nullable) NSDictionary *lastRelease;
/// Floating button center as a fraction of the screen (0...1), or (-1,-1) for the default spot.
@property(nonatomic) double buttonX;
@property(nonatomic) double buttonY;

- (instancetype)initWithPath:(NSString *)path;
- (void)save;

@end

NS_ASSUME_NONNULL_END
