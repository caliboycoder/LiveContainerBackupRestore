#import "LCBDefaults.h"
#import "LCBCommon.h"

BOOL LCBIsRestorableDefaultsKey(NSString *key) {
    static NSSet<NSString *> *extraKeys;
    static NSSet<NSString *> *blockedKeys;
    static NSArray<NSString *> *blockedPrefixes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      // Settings LiveContainer stores without the "LC" prefix (@AppStorage in LiveContainerSwiftUI).
      extraKeys = [NSSet setWithArray:@[ @"darkModeIcon", @"dynamicColors", @"BKNoWatchdogs" ]];
      blockedKeys = [NSSet setWithArray:@[
          // certificate and signing state of the install that made the backup
          @"LCCertificatePassword", @"LCCertificateData", @"LCCertificateTeamId", @"LCCertificateUpdateDate", @"LCAppGroupID",
          @"LCBundleIdChecked", @"LCNeedToAcquireJIT", @"LCDeviceUDID", @"LCLastIOSBuildVersion",
          // developer and debugging switches that should not come back silently
          @"LCLoadTweaksToSelf", @"LCWaitForDebugger", @"LC32BitTranslationLayerLogFile", @"LCOpenSideStore"
      ]];
      blockedPrefixes = @[ @"LCLaunchExtension", @"LCBundleID." ];
    });
    if (![key isKindOfClass:NSString.class]) {
        return NO;
    }
    if ([extraKeys containsObject:key]) {
        return YES;
    }
    if (![key hasPrefix:@"LC"] || [blockedKeys containsObject:key]) {
        return NO;
    }
    for (NSString *prefix in blockedPrefixes) {
        if ([key hasPrefix:prefix]) {
            return NO;
        }
    }
    return YES;
}

NSDictionary<NSString *, id> *LCBFilterDefaults(NSDictionary *values) {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    if (![values isKindOfClass:NSDictionary.class]) {
        return result;
    }
    [values enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
      if (!LCBIsRestorableDefaultsKey(key)) {
          return;
      }
      if (![NSPropertyListSerialization propertyList:value isValidForFormat:NSPropertyListBinaryFormat_v1_0]) {
          return;
      }
      result[key] = value;
    }];
    return result;
}

@implementation LCBDefaults

+ (NSDictionary<NSString *, id> *)restorableValuesInPlistAtPath:(NSString *)path {
    if (!path) {
        return @{};
    }
    NSDictionary *values = [NSDictionary dictionaryWithContentsOfFile:path];
    return LCBFilterDefaults(values ?: @{});
}

+ (NSUInteger)applyValues:(NSDictionary *)values toDefaults:(NSUserDefaults *)defaults {
    if (!defaults || ![values isKindOfClass:NSDictionary.class]) {
        return 0;
    }
    NSDictionary *filtered = LCBFilterDefaults(values);
    [filtered enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
      [defaults setObject:value forKey:key];
    }];
    [defaults synchronize];
    return filtered.count;
}

@end
