#import "LCBKeychain.h"
#import "LCBCommon.h"

#import <Security/Security.h>

NSString *const LCBKeychainGroupBase = @"com.kdt.livecontainer.shared";

// Inside a guest app LiveContainer rebinds SecItem* (SecItem.m) so every call is forced into
// that app's own access group, and its dlsym hook returns the replacement too. A function
// pointer stored in __DATA (not the GOT) still points at the real function: LiveContainer uses
// the same pattern for its own orig_SecItem* pointers. `volatile` keeps the compiler from
// turning the indirect call back into a direct (rebound) one.
__attribute__((visibility("hidden"))) OSStatus (*volatile lcb_real_SecItemCopyMatching)(CFDictionaryRef, CFTypeRef *) = SecItemCopyMatching;
__attribute__((visibility("hidden"))) OSStatus (*volatile lcb_real_SecItemAdd)(CFDictionaryRef, CFTypeRef *) = SecItemAdd;

BOOL LCBIsLiveContainerAccessGroup(NSString *group) {
    if (![group isKindOfClass:NSString.class]) {
        return NO;
    }
    NSRange dot = [group rangeOfString:@"."];
    if (dot.location == NSNotFound || dot.location == 0) {
        return NO;
    }
    NSString *rest = [group substringFromIndex:dot.location + 1];
    if ([rest isEqualToString:LCBKeychainGroupBase]) {
        return YES;
    }
    NSString *prefix = [LCBKeychainGroupBase stringByAppendingString:@"."];
    if (![rest hasPrefix:prefix]) {
        return NO;
    }
    NSString *number = [rest substringFromIndex:prefix.length];
    if (number.length == 0) {
        return NO;
    }
    return [number rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound;
}

NSString *LCBRewriteAccessGroup(NSString *group, NSString *teamID) {
    if (teamID.length == 0 || !LCBIsLiveContainerAccessGroup(group)) {
        return group;
    }
    NSRange dot = [group rangeOfString:@"."];
    return [teamID stringByAppendingString:[group substringFromIndex:dot.location]];
}

static BOOL LCBIsPlistValue(id value) {
    return [value isKindOfClass:NSString.class] || [value isKindOfClass:NSData.class] || [value isKindOfClass:NSNumber.class] ||
           [value isKindOfClass:NSDate.class];
}

NSDictionary *LCBSanitizeKeychainItem(NSDictionary *item, NSString *itemClass) {
    if (![item[(__bridge id)kSecValueData] isKindOfClass:NSData.class]) {
        return nil; // no exportable data
    }
    if (item[(__bridge id)kSecAttrTokenID]) {
        return nil; // Secure Enclave key: the private part never leaves the device
    }
    NSMutableDictionary *clean = [NSMutableDictionary dictionary];
    [item enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
      if ([key isKindOfClass:NSString.class] && LCBIsPlistValue(value)) {
          clean[key] = value;
      }
    }];
    [clean removeObjectsForKeys:@[ @"persistref", @"v_PersistentRef", @"v_Ref", @"musr" ]];
    clean[@"class"] = itemClass;
    return clean;
}

static NSSet<NSString *> *LCBMinimalKeys(NSString *itemClass) {
    static NSDictionary<NSString *, NSSet *> *sets;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      NSArray *common = @[ @"agrp", @"labl", @"alis", @"pdmn", @"sync", @"v_Data" ];
      NSArray *password = @[ @"acct", @"gena", @"desc", @"icmt", @"crtr", @"type", @"invi", @"nega" ];
      sets = @{
          @"genp" : [NSSet setWithArray:[[common arrayByAddingObjectsFromArray:password] arrayByAddingObject:@"svce"]],
          @"inet" : [NSSet setWithArray:[[common arrayByAddingObjectsFromArray:password]
                                            arrayByAddingObjectsFromArray:@[ @"srvr", @"sdmn", @"ptcl", @"atyp", @"port", @"path" ]]],
          @"cert" : [NSSet setWithArray:common],
          @"keys" : [NSSet setWithArray:[common arrayByAddingObjectsFromArray:@[
              @"kcls", @"type", @"bsiz", @"atag", @"klbl", @"perm", @"encr", @"decr", @"drve", @"sign", @"vrfy", @"wrap", @"unwp"
          ]]],
      };
    });
    return sets[itemClass] ?: [NSSet setWithArray:@[ @"agrp", @"v_Data" ]];
}

static id LCBSecClassForName(NSString *name) {
    if ([name isEqualToString:@"genp"]) return (__bridge id)kSecClassGenericPassword;
    if ([name isEqualToString:@"inet"]) return (__bridge id)kSecClassInternetPassword;
    if ([name isEqualToString:@"cert"]) return (__bridge id)kSecClassCertificate;
    if ([name isEqualToString:@"keys"]) return (__bridge id)kSecClassKey;
    return nil;
}

NSDictionary *LCBAddAttributesForItem(NSDictionary *item, NSString *teamID, BOOL minimal) {
    NSString *itemClass = item[@"class"];
    NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
    if (minimal) {
        NSSet *keep = LCBMinimalKeys(itemClass);
        [item enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
          if ([keep containsObject:key]) attrs[key] = value;
        }];
    } else {
        [attrs addEntriesFromDictionary:item];
        // Attributes iOS sets itself; passing them makes SecItemAdd fail with errSecParam.
        [attrs removeObjectsForKeys:@[
            @"class", @"cdat", @"mdat", @"sha1", @"musr", @"persistref", @"v_PersistentRef", @"v_Ref", @"accc", @"tomb", @"UUID",
            @"pkhh", @"skid", @"issr", @"slnr", @"subj", @"ctyp", @"cenc", @"esiz", @"asiz"
        ]];
    }
    if ([attrs[@"agrp"] isKindOfClass:NSString.class]) {
        attrs[@"agrp"] = LCBRewriteAccessGroup(attrs[@"agrp"], teamID);
    }
    id secClass = LCBSecClassForName(itemClass);
    if (secClass) {
        attrs[(__bridge id)kSecClass] = secClass;
    }
    return attrs;
}

@implementation LCBKeychainImportReport
@end

@implementation LCBKeychain

+ (NSArray<NSDictionary *> *)copyItemsOfClass:(NSString *)name {
    NSMutableDictionary *query = [@{
        (__bridge id)kSecClass : LCBSecClassForName(name),
        (__bridge id)kSecMatchLimit : (__bridge id)kSecMatchLimitAll,
        (__bridge id)kSecReturnAttributes : @YES,
        (__bridge id)kSecReturnData : @YES,
        (__bridge id)kSecAttrSynchronizable : (__bridge id)kSecAttrSynchronizableAny,
    } mutableCopy];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    query[(__bridge id)kSecUseAuthenticationUI] = (__bridge id)kSecUseAuthenticationUISkip;
#pragma clang diagnostic pop

    CFTypeRef result = NULL;
    OSStatus status = lcb_real_SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound) {
        return @[];
    }
    if (status == errSecSuccess) {
        id items = CFBridgingRelease(result);
        return [items isKindOfClass:NSArray.class] ? items : @[];
    }
    if (status != errSecParam) {
        LCBLog(@"keychain: reading %@ failed (%d)", name, (int)status);
        return @[];
    }
    // Some classes refuse data + match-all in one query: list persistent refs, then read each item.
    [query removeObjectForKey:(__bridge id)kSecReturnData];
    query[(__bridge id)kSecReturnPersistentRef] = @YES;
    result = NULL;
    status = lcb_real_SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status != errSecSuccess) {
        LCBLog(@"keychain: listing %@ failed (%d)", name, (int)status);
        return @[];
    }
    NSArray *listed = CFBridgingRelease(result);
    NSMutableArray *items = [NSMutableArray array];
    for (NSDictionary *attrs in listed) {
        NSData *ref = attrs[(__bridge id)kSecValuePersistentRef];
        if (![ref isKindOfClass:NSData.class]) continue;
        CFTypeRef data = NULL;
        NSDictionary *one = @{(__bridge id)kSecValuePersistentRef : ref, (__bridge id)kSecReturnData : @YES};
        if (lcb_real_SecItemCopyMatching((__bridge CFDictionaryRef)one, &data) == errSecSuccess) {
            NSMutableDictionary *full = [attrs mutableCopy];
            full[(__bridge id)kSecValueData] = CFBridgingRelease(data);
            [items addObject:full];
        }
    }
    return items;
}

+ (NSArray<NSDictionary *> *)exportItemsSkipped:(NSUInteger *)skipped groups:(NSUInteger *)groupCount {
    NSMutableArray *exported = [NSMutableArray array];
    NSMutableSet *groups = [NSMutableSet set];
    NSUInteger skippedCount = 0;
    for (NSString *name in @[ @"genp", @"inet", @"cert", @"keys" ]) {
        for (NSDictionary *item in [self copyItemsOfClass:name]) {
            if (![item isKindOfClass:NSDictionary.class] || !LCBIsLiveContainerAccessGroup(item[@"agrp"])) {
                continue;
            }
            NSDictionary *clean = LCBSanitizeKeychainItem(item, name);
            if (!clean) {
                skippedCount++;
                continue;
            }
            [groups addObject:item[@"agrp"]];
            [exported addObject:clean];
        }
    }
    LCBLog(@"keychain: exported %lu items from %lu groups, skipped %lu", (unsigned long)exported.count, (unsigned long)groups.count,
           (unsigned long)skippedCount);
    if (skipped) *skipped = skippedCount;
    if (groupCount) *groupCount = groups.count;
    return exported;
}

+ (LCBKeychainImportReport *)importItems:(NSArray<NSDictionary *> *)items teamID:(NSString *)teamID {
    LCBKeychainImportReport *report = [LCBKeychainImportReport new];
    for (NSDictionary *item in items) {
        if (![item isKindOfClass:NSDictionary.class] || !LCBSecClassForName(item[@"class"])) {
            report.failed++;
            continue;
        }
        NSDictionary *full = LCBAddAttributesForItem(item, teamID, NO);
        OSStatus status = lcb_real_SecItemAdd((__bridge CFDictionaryRef)full, NULL);
        if (status != errSecSuccess && status != errSecDuplicateItem) {
            NSMutableDictionary *minimal = [LCBAddAttributesForItem(item, teamID, YES) mutableCopy];
            status = lcb_real_SecItemAdd((__bridge CFDictionaryRef)minimal, NULL);
            if (status != errSecSuccess && status != errSecDuplicateItem && minimal[@"sync"]) {
                [minimal removeObjectForKey:@"sync"];
                status = lcb_real_SecItemAdd((__bridge CFDictionaryRef)minimal, NULL);
            }
        }
        if (status == errSecSuccess) {
            report.added++;
        } else if (status == errSecDuplicateItem) {
            report.alreadyPresent++;
        } else {
            report.failed++;
            LCBLog(@"keychain: could not add a %@ item to %@ (%d)", item[@"class"], full[@"agrp"], (int)status);
        }
    }
    LCBLog(@"keychain: added %lu, already present %lu, failed %lu", (unsigned long)report.added, (unsigned long)report.alreadyPresent,
           (unsigned long)report.failed);
    return report;
}

@end
