// Guest app logins: LiveContainer stores each container's keychain items in the access groups
// <TEAMID>.com.kdt.livecontainer.shared[.1-127] (LiveContainer/Tweaks/SecItem.m).

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Suffix shared by every LiveContainer keychain access group (after "<TEAMID>.").
FOUNDATION_EXPORT NSString *const LCBKeychainGroupBase; // "com.kdt.livecontainer.shared"

/// YES for "<TEAMID>.com.kdt.livecontainer.shared" and "<TEAMID>.com.kdt.livecontainer.shared.<n>".
FOUNDATION_EXPORT BOOL LCBIsLiveContainerAccessGroup(NSString *_Nullable group);

/// Replaces the team prefix of a LiveContainer access group. Returns `group` unchanged when
/// `teamID` is empty or the group is not a LiveContainer group.
FOUNDATION_EXPORT NSString *LCBRewriteAccessGroup(NSString *group, NSString *_Nullable teamID);

/// Copy of a SecItemCopyMatching result dictionary that keeps only property-list values and
/// drops attributes iOS computes itself. Adds "class" (genp/inet/cert/keys).
FOUNDATION_EXPORT NSDictionary *_Nullable LCBSanitizeKeychainItem(NSDictionary *item, NSString *itemClass);

/// Attributes to hand to SecItemAdd for a stored item (without `class` mapping changes):
/// `minimal` keeps only the attributes that identify the item and its data.
FOUNDATION_EXPORT NSDictionary *LCBAddAttributesForItem(NSDictionary *item, NSString *_Nullable teamID, BOOL minimal);

@interface LCBKeychainImportReport : NSObject
@property(nonatomic) NSUInteger added;
@property(nonatomic) NSUInteger alreadyPresent;
@property(nonatomic) NSUInteger failed;
@end

@interface LCBKeychain : NSObject

/// Reads every password, certificate and software key in LiveContainer's access groups,
/// including the item data. Items that need Face ID / passcode are skipped and counted.
+ (NSArray<NSDictionary *> *)exportItemsSkipped:(NSUInteger *)skipped groups:(NSUInteger *_Nullable)groupCount;

/// Adds items, moving them to `teamID`'s access groups. Existing items are kept as they are.
+ (LCBKeychainImportReport *)importItems:(NSArray<NSDictionary *> *)items teamID:(nullable NSString *)teamID;

@end

NS_ASSUME_NONNULL_END
