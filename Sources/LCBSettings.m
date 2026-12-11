#import "LCBSettings.h"
#import "LCBCommon.h"

@implementation LCBSettings {
    NSString *_path;
}

- (instancetype)initWithPath:(NSString *)path {
    if ((self = [super init])) {
        _path = [path copy];
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:path];
        if (![d isKindOfClass:NSDictionary.class]) {
            d = @{};
        }
        _includeCaches = [d[@"includeCaches"] boolValue];
        _includeKeychain = d[@"includeKeychain"] ? [d[@"includeKeychain"] boolValue] : YES;
        _showButtonInLiveContainer = d[@"showButtonInLiveContainer"] ? [d[@"showButtonInLiveContainer"] boolValue] : YES;
        _showButtonInApps = [d[@"showButtonInApps"] boolValue];
        _destinationBookmark = [d[@"destinationBookmark"] isKindOfClass:NSData.class] ? d[@"destinationBookmark"] : nil;
        _destinationName = [d[@"destinationName"] isKindOfClass:NSString.class] ? d[@"destinationName"] : nil;
        _lastBackupDate = [d[@"lastBackupDate"] isKindOfClass:NSDate.class] ? d[@"lastBackupDate"] : nil;
        _lastBackupName = [d[@"lastBackupName"] isKindOfClass:NSString.class] ? d[@"lastBackupName"] : nil;
        _lastBackupBytes = [d[@"lastBackupBytes"] unsignedLongLongValue];
        _lastUpdateCheck = [d[@"lastUpdateCheck"] isKindOfClass:NSDate.class] ? d[@"lastUpdateCheck"] : nil;
        _lastRelease = [d[@"lastRelease"] isKindOfClass:NSDictionary.class] ? d[@"lastRelease"] : nil;
        _buttonX = d[@"buttonX"] ? [d[@"buttonX"] doubleValue] : -1;
        _buttonY = d[@"buttonY"] ? [d[@"buttonY"] doubleValue] : -1;
    }
    return self;
}

- (void)save {
    NSMutableDictionary *d = [@{
        @"includeCaches" : @(self.includeCaches),
        @"includeKeychain" : @(self.includeKeychain),
        @"showButtonInLiveContainer" : @(self.showButtonInLiveContainer),
        @"showButtonInApps" : @(self.showButtonInApps),
        @"lastBackupBytes" : @(self.lastBackupBytes),
        @"buttonX" : @(self.buttonX),
        @"buttonY" : @(self.buttonY),
    } mutableCopy];
    if (self.destinationBookmark) d[@"destinationBookmark"] = self.destinationBookmark;
    if (self.destinationName) d[@"destinationName"] = self.destinationName;
    if (self.lastBackupDate) d[@"lastBackupDate"] = self.lastBackupDate;
    if (self.lastBackupName) d[@"lastBackupName"] = self.lastBackupName;
    if (self.lastUpdateCheck) d[@"lastUpdateCheck"] = self.lastUpdateCheck;
    if (self.lastRelease) d[@"lastRelease"] = self.lastRelease;
    [NSFileManager.defaultManager createDirectoryAtPath:_path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    if (![d writeToFile:_path atomically:YES]) {
        LCBLog(@"settings: could not save %@", _path);
    }
}

@end
