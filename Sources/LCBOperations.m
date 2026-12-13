#import "LCBOperations.h"
#import "LCBArchive.h"
#import "LCBCommon.h"
#import "LCBDefaults.h"
#import "LCBKeychain.h"
#import "LCBRestoreEngine.h"
#import "LCBSigning.h"

#include <errno.h>
#include <stdio.h>
#include <sys/sysctl.h>

static NSString *const LCBManifestName = @"manifest.plist";
static NSString *const LCBSettingsName = @"settings.plist";
static NSString *const LCBKeychainName = @"keychain.plist";
static const uint64_t LCBRestoreSpaceMargin = 256ull * 1024 * 1024;

static NSString *LCBDeviceModel(void) {
    char buf[64] = {0};
    size_t size = sizeof(buf) - 1;
    if (sysctlbyname("hw.machine", buf, &size, NULL, 0) == 0) {
        return @(buf);
    }
    return @"unknown";
}

static NSData *LCBPlistData(id object) {
    return [NSPropertyListSerialization dataWithPropertyList:object format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
}

static id LCBPlistObject(NSData *data) {
    return data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil] : nil;
}

static void LCBReportPhase(LCBPhaseProgress progress, NSString *phase, double fraction, NSString *detail) {
    if (progress) progress(phase, fraction, detail);
}

#pragma mark - Model classes

@implementation LCBBackupRequest
@end

@implementation LCBBackupResult
@end

@implementation LCBRestoreResult
@end

@implementation LCBBackupInfo

- (NSDate *)createdAt {
    id value = self.manifest[@"createdAt"];
    return [value isKindOfClass:NSDate.class] ? value : nil;
}

- (uint64_t)dataBytes {
    return [self.manifest[@"totals"][@"bytes"] unsignedLongLongValue];
}

- (NSArray<LCBAppRecord *> *)apps {
    NSMutableArray *apps = [NSMutableArray array];
    for (NSDictionary *d in self.manifest[@"apps"]) {
        LCBAppRecord *app = [LCBAppRecord recordWithDictionary:d];
        if (app) [apps addObject:app];
    }
    return apps;
}

- (NSString *)sourceTeamID {
    id v = self.manifest[@"liveContainer"][@"teamID"];
    return [v isKindOfClass:NSString.class] ? v : nil;
}

- (NSString *)sourceLCVersion {
    id v = self.manifest[@"liveContainer"][@"version"];
    return [v isKindOfClass:NSString.class] ? v : nil;
}

- (NSString *)sourceDevice {
    NSDictionary *d = self.manifest[@"device"];
    if (![d isKindOfClass:NSDictionary.class]) return nil;
    return [NSString stringWithFormat:@"%@, %@", d[@"model"] ?: @"?", d[@"system"] ?: @"?"];
}

- (BOOL)hasSideStoreData {
    return [self.manifest[@"hasSideStoreData"] boolValue];
}

- (BOOL)includesCaches {
    return [self.manifest[@"options"][@"includeCaches"] boolValue];
}

@end

#pragma mark - Operations

@implementation LCBOperations

+ (NSString *)uniqueBackupPathInDirectory:(NSString *)directory {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"yyyy-MM-dd-HHmm";
    NSString *base = [@"LiveContainer-" stringByAppendingString:[f stringFromDate:NSDate.date]];
    NSString *path = [directory stringByAppendingPathComponent:[base stringByAppendingPathExtension:LCBBackupExtension]];
    for (int i = 2; [NSFileManager.defaultManager fileExistsAtPath:path]; i++) {
        NSString *name = [[NSString stringWithFormat:@"%@-%d", base, i] stringByAppendingPathExtension:LCBBackupExtension];
        path = [directory stringByAppendingPathComponent:name];
    }
    return path;
}

+ (NSArray<LCBArchiveSource *> *)sourcesForEnvironment:(LCBEnvironment *)env {
    NSMutableArray *sources = [NSMutableArray arrayWithObject:[LCBArchiveSource sourceWithBaseDir:env.lcHome subpath:LCBArchiveDocumentsDir]];
    if (env.appGroupPath) {
        [sources addObject:[LCBArchiveSource sourceWithBaseDir:env.appGroupPath subpath:LCBArchiveAppGroupDir]];
    }
    return sources;
}

+ (NSArray<LCBAppRecord *> *)installedAppsInEnvironment:(LCBEnvironment *)env includeCaches:(BOOL)includeCaches scan:(LCBScanResult **)scanOut {
    LCBScanResult *scan = [LCBScanner scanSources:[self sourcesForEnvironment:env] includeCaches:includeCaches shouldStop:nil];
    if (scanOut) *scanOut = scan;
    NSMutableArray *apps = [NSMutableArray array];
    [apps addObjectsFromArray:[LCBScanner appsInApplicationsFolder:[env.documentsPath stringByAppendingPathComponent:@"Applications"]
                                                          location:@"private"
                                                     archivePrefix:LCBArchiveDocumentsDir
                                                              scan:scan]];
    if (env.appGroupLiveContainerPath) {
        [apps addObjectsFromArray:[LCBScanner appsInApplicationsFolder:[env.appGroupLiveContainerPath stringByAppendingPathComponent:@"Applications"]
                                                              location:@"shared"
                                                         archivePrefix:LCBArchiveAppGroupDir
                                                                  scan:scan]];
    }
    return apps;
}

+ (LCBBackupResult *)backupWithEnvironment:(LCBEnvironment *)env
                                   request:(LCBBackupRequest *)request
                                  progress:(LCBPhaseProgress)progress
                                 cancelled:(LCBCancelCheck)cancelled
                                     error:(NSError **)error {
    if (env.isLiveProcess) {
        if (error) *error = LCBMakeError(LCBErrorUnsupported, @"Backups cannot run in a multitask window. Open the app normally, or use LiveContainer itself.");
        return nil;
    }
    if (!LCBIsAcceptablePassword(request.password)) {
        if (error) *error = LCBMakeError(LCBErrorGeneric, @"The password must have at least %lu characters.", (unsigned long)LCBMinimumPasswordLength);
        return nil;
    }
    LCBLog(@"backup: start -> %@ (caches %d, keychain %d)", request.destinationPath.lastPathComponent, request.includeCaches, request.includeKeychain);

    LCBReportPhase(progress, @"Scanning", -1, @"Counting apps and files…");
    LCBScanResult *scan = nil;
    NSArray<LCBAppRecord *> *apps = [self installedAppsInEnvironment:env includeCaches:request.includeCaches scan:&scan];
    if (cancelled && cancelled()) {
        if (error) *error = LCBMakeError(LCBErrorCancelled, @"Backup cancelled.");
        return nil;
    }

    NSArray *keychainItems = @[];
    NSUInteger keychainSkipped = 0, keychainGroups = 0;
    if (request.includeKeychain) {
        LCBReportPhase(progress, @"Reading logins", -1, @"Exporting keychain items…");
        keychainItems = [LCBKeychain exportItemsSkipped:&keychainSkipped groups:&keychainGroups];
    }

    NSDictionary *settings = @{
        @"private" : [LCBDefaults restorableValuesInPlistAtPath:env.privatePreferencesPath],
        @"shared" : [LCBDefaults restorableValuesInPlistAtPath:env.sharedPreferencesPath],
    };

    NSMutableArray *appDicts = [NSMutableArray array];
    for (LCBAppRecord *app in apps) {
        [appDicts addObject:app.dictionaryRepresentation];
    }
    BOOL hasSideStore = [NSFileManager.defaultManager fileExistsAtPath:[env.documentsPath stringByAppendingPathComponent:@"SideStore"]];
    NSDictionary *manifest = @{
        @"format" : LCBFormatName,
        @"formatVersion" : @(LCBFormatVersion),
        @"toolVersion" : LCBToolVersion,
        @"createdAt" : NSDate.date,
        @"liveContainer" : @{
            @"version" : env.lcVersion ?: @"",
            @"bundleID" : env.lcBundleID ?: @"",
            @"teamID" : env.teamID ?: @"",
            @"appGroupID" : env.appGroupID ?: @"",
        },
        @"device" : @{@"model" : LCBDeviceModel(), @"system" : NSProcessInfo.processInfo.operatingSystemVersionString},
        @"host" : env.hostName,
        @"options" : @{@"includeCaches" : @(request.includeCaches), @"includeKeychain" : @(request.includeKeychain)},
        @"totals" : @{@"files" : @(scan.fileCount), @"bytes" : @(scan.totalBytes), @"excludedCacheBytes" : @(scan.excludedCacheBytes)},
        @"apps" : appDicts,
        @"keychain" : @{@"items" : @(keychainItems.count), @"skipped" : @(keychainSkipped), @"groups" : @(keychainGroups)},
        @"settings" : @{@"private" : @([settings[@"private"] count]), @"shared" : @([settings[@"shared"] count])},
        @"hasSideStoreData" : @(hasSideStore),
    };

    NSMutableArray *meta = [NSMutableArray arrayWithObjects:@[ LCBManifestName, LCBPlistData(manifest) ], @[ LCBSettingsName, LCBPlistData(settings) ], nil];
    if (request.includeKeychain) {
        [meta addObject:@[ LCBKeychainName, LCBPlistData(@{@"teamID" : env.teamID ?: @"", @"items" : keychainItems}) ]];
    }
    for (NSArray *entry in meta) {
        if (![entry[1] isKindOfClass:NSData.class]) {
            if (error) *error = LCBMakeError(LCBErrorGeneric, @"Could not encode %@.", entry[0]);
            return nil;
        }
    }

    uint64_t total = MAX(scan.totalBytes, 1);
    NSString *sizeText = LCBFormatBytes(scan.totalBytes);
    BOOL ok = [LCBArchive writeArchiveAtPath:request.destinationPath
                                    password:request.password
                                 metaEntries:meta
                                     sources:[self sourcesForEnvironment:env]
                               includeCaches:request.includeCaches
                                    progress:^BOOL(uint64_t done) {
                                      if (cancelled && cancelled()) return NO;
                                      NSString *detail = [NSString stringWithFormat:@"%@ of %@", LCBFormatBytes(MIN(done, scan.totalBytes)), sizeText];
                                      LCBReportPhase(progress, @"Writing backup", MIN(1.0, (double)done / (double)total), detail);
                                      return YES;
                                    }
                                       error:error];
    if (!ok) {
        LCBLog(@"backup: failed: %@", error ? (*error).localizedDescription : @"?");
        return nil;
    }
    LCBBackupResult *result = [LCBBackupResult new];
    result.path = request.destinationPath;
    result.fileBytes = [[NSFileManager.defaultManager attributesOfItemAtPath:request.destinationPath error:nil] fileSize];
    result.dataBytes = scan.totalBytes;
    result.excludedCacheBytes = scan.excludedCacheBytes;
    result.appCount = apps.count;
    result.keychainItems = keychainItems.count;
    result.keychainSkipped = keychainSkipped;
    result.keychainGroups = keychainGroups;
    LCBLog(@"backup: done, %lu apps, %@ of data -> %@ file", (unsigned long)apps.count, LCBFormatBytes(scan.totalBytes), LCBFormatBytes(result.fileBytes));
    return result;
}

+ (LCBBackupInfo *)inspectBackupAtPath:(NSString *)path password:(NSString *)password error:(NSError **)error {
    NSDictionary<NSString *, NSData *> *meta = [LCBArchive readMetaAtPath:path password:password error:error];
    if (!meta) {
        return nil;
    }
    NSDictionary *manifest = LCBPlistObject(meta[LCBManifestName]);
    if (![manifest isKindOfClass:NSDictionary.class] || ![manifest[@"format"] isEqual:LCBFormatName]) {
        if (error) *error = LCBMakeError(LCBErrorInvalidBackup, @"The backup manifest is not readable.");
        return nil;
    }
    if ([manifest[@"formatVersion"] integerValue] > LCBFormatVersion) {
        if (error) *error = LCBMakeError(LCBErrorUnsupported, @"This backup was made by a newer LiveContainerBackupRestore (%@). Update LiveContainerBackupRestore first.", manifest[@"toolVersion"]);
        return nil;
    }
    LCBBackupInfo *info = [LCBBackupInfo new];
    info.manifest = manifest;
    NSDictionary *settings = LCBPlistObject(meta[LCBSettingsName]);
    info.settings = [settings isKindOfClass:NSDictionary.class] ? settings : @{};
    NSDictionary *keychain = LCBPlistObject(meta[LCBKeychainName]);
    NSArray *items = [keychain isKindOfClass:NSDictionary.class] ? keychain[@"items"] : nil;
    info.keychainItems = [items isKindOfClass:NSArray.class] ? items : @[];
    return info;
}

+ (LCBRestoreResult *)restoreWithEnvironment:(LCBEnvironment *)env
                                        info:(LCBBackupInfo *)info
                                        path:(NSString *)path
                                    password:(NSString *)password
                            restoreSideStore:(BOOL)restoreSideStore
                                    progress:(LCBPhaseProgress)progress
                                   cancelled:(LCBCancelCheck)cancelled
                                  beforeSwap:(void (^)(void))beforeSwap
                                       error:(NSError **)error {
    if (env.isLiveProcess) {
        if (error) *error = LCBMakeError(LCBErrorUnsupported, @"Restore cannot run in a multitask window. Open the app normally, or use LiveContainer itself.");
        return nil;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *work = env.workPath;
    NSString *staging = [work stringByAppendingPathComponent:@"staging"];
    NSString *previous = [work stringByAppendingPathComponent:@"previous"];
    NSString *journal = [work stringByAppendingPathComponent:@"restore-journal.plist"];

    if ([fm fileExistsAtPath:journal]) {
        if (error) *error = LCBMakeError(LCBErrorGeneric, @"An earlier restore was interrupted. Restart LiveContainer so LiveContainerBackupRestore can undo it, then try again.");
        return nil;
    }
    [fm removeItemAtPath:staging error:nil];
    [fm removeItemAtPath:previous error:nil];

    uint64_t needed = info.dataBytes + LCBRestoreSpaceMargin;
    uint64_t available = LCBAvailableBytes(env.documentsPath);
    if (available > 0 && available < needed) {
        if (error) *error = LCBMakeError(LCBErrorNoSpace, @"Restoring needs about %@ free, but only %@ is available.", LCBFormatBytes(needed), LCBFormatBytes(available));
        return nil;
    }
    if (![fm createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }
    LCBLog(@"restore: start from %@ (%@ of data, %@ free, LiveContainer %@ -> %@, team %@ -> %@)", path.lastPathComponent,
           LCBFormatBytes(info.dataBytes), LCBFormatBytes(available), info.sourceLCVersion ?: @"?", env.lcVersion ?: @"?", info.sourceTeamID ?: @"?",
           env.teamID ?: @"?");

    uint64_t total = MAX(info.dataBytes, 1);
    NSString *sizeText = LCBFormatBytes(info.dataBytes);
    BOOL ok = [LCBArchive extractArchiveAtPath:path
                                      password:password
                                   toDirectory:staging
                                      progress:^BOOL(uint64_t done) {
                                        if (cancelled && cancelled()) return NO;
                                        NSString *detail = [NSString stringWithFormat:@"%@ of %@", LCBFormatBytes(MIN(done, info.dataBytes)), sizeText];
                                        LCBReportPhase(progress, @"Unpacking", MIN(1.0, (double)done / (double)total), detail);
                                        return YES;
                                      }
                                         error:error];
    if (!ok || (cancelled && cancelled())) {
        if (ok && error) *error = LCBMakeError(LCBErrorCancelled, @"Restore cancelled.");
        [fm removeItemAtPath:staging error:nil];
        return nil;
    }

    NSError *preserveError = nil;
    if (![LCBRestoreEngine preserveDylib:env.dylibPath documentsPath:env.documentsPath appGroupLiveContainer:env.appGroupLiveContainerPath staging:staging error:&preserveError]) {
        LCBLog(@"restore: could not keep the LiveContainerBackupRestore dylib: %@", preserveError.localizedDescription);
    }

    // Restored tweaks are signed with the certificate of the install that made the backup. Sign
    // them now with this LiveContainer's certificate, so LiveContainer can load them right away.
    if ([LCBSigning canSign]) {
        NSMutableArray<NSString *> *unsigned_ = [NSMutableArray array];
        for (NSString *folder in @[ @"Documents/Tweaks", @"LiveContainer/Tweaks" ]) {
            [unsigned_ addObjectsFromArray:[LCBSigning unloadableTweaksInFolder:[staging stringByAppendingPathComponent:folder]]];
        }
        if (unsigned_.count > 0) {
            LCBReportPhase(progress, @"Signing tweaks", -1, [NSString stringWithFormat:@"%lu tweaks", (unsigned long)unsigned_.count]);
            NSError *signError = nil;
            if (![LCBSigning signFiles:unsigned_ error:&signError]) {
                LCBLog(@"restore: signing restored tweaks failed: %@", signError.localizedDescription);
            }
        }
    }

    NSMutableArray<NSString *> *warnings = [NSMutableArray array];
    NSArray<LCBSwapStep *> *steps = [LCBRestoreEngine planWithStaging:staging
                                                        documentsPath:env.documentsPath
                                                appGroupLiveContainer:env.appGroupLiveContainerPath
                                                          previousDir:previous
                                                     restoreSideStore:restoreSideStore
                                                             warnings:warnings];
    if (steps.count == 0) {
        [fm removeItemAtPath:staging error:nil];
        if (error) *error = LCBMakeError(LCBErrorInvalidBackup, @"The backup contains no LiveContainer data.");
        return nil;
    }

    LCBRestoreResult *result = [LCBRestoreResult new];
    result.appCount = info.apps.count;
    NSString *oldTeam = info.sourceTeamID;
    result.teamChanged = oldTeam.length > 0 && env.teamID.length > 0 && ![oldTeam isEqualToString:env.teamID];
    if (info.keychainItems.count > 0) {
        LCBReportPhase(progress, @"Restoring logins", -1, [NSString stringWithFormat:@"%lu keychain items", (unsigned long)info.keychainItems.count]);
        LCBKeychainImportReport *report = [LCBKeychain importItems:info.keychainItems teamID:env.teamID];
        result.keychainAdded = report.added;
        result.keychainPresent = report.alreadyPresent;
        result.keychainFailed = report.failed;
    }

    LCBReportPhase(progress, @"Finishing", -1, @"LiveContainer closes in a moment…");
    if (beforeSwap) beforeSwap();
    NSError *swapError = nil;
    if (![LCBRestoreEngine executeSteps:steps journalPath:journal error:&swapError]) {
        LCBLog(@"restore: swap failed: %@", swapError.localizedDescription);
        [fm removeItemAtPath:staging error:nil];
        if (error) *error = LCBMakeError(LCBErrorIO, @"Replacing the data failed, and your current data was put back. (%@)", swapError.localizedDescription);
        return nil;
    }
    result.settingsRestored = [LCBDefaults applyValues:info.settings[@"private"] toDefaults:env.lcDefaults] +
                              [LCBDefaults applyValues:info.settings[@"shared"] toDefaults:env.lcSharedDefaults];
    result.warnings = warnings;

    NSDictionary *summary = @{
        @"date" : NSDate.date,
        @"backupCreated" : info.createdAt ?: NSDate.distantPast,
        @"apps" : @(result.appCount),
        @"keychainAdded" : @(result.keychainAdded),
        @"keychainPresent" : @(result.keychainPresent),
        @"keychainFailed" : @(result.keychainFailed),
        @"settings" : @(result.settingsRestored),
        @"teamChanged" : @(result.teamChanged),
        @"warnings" : warnings,
        @"shown" : @NO,
    };
    [LCBPlistData(summary) writeToFile:[work stringByAppendingPathComponent:@"last-restore.plist"] atomically:YES];
    LCBLog(@"restore: done, %lu apps, keychain +%lu/=%lu/!%lu, %lu settings", (unsigned long)result.appCount, (unsigned long)result.keychainAdded,
           (unsigned long)result.keychainPresent, (unsigned long)result.keychainFailed, (unsigned long)result.settingsRestored);
    return result;
}

+ (void)migrateLegacyWorkFolderInEnvironment:(LCBEnvironment *)env {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *legacy = [env.documentsPath stringByAppendingPathComponent:LCBLegacyWorkFolderName];
    if (env.isLiveProcess || ![fm fileExistsAtPath:legacy] || [fm fileExistsAtPath:env.workPath]) {
        return;
    }
    if (rename(legacy.fileSystemRepresentation, env.workPath.fileSystemRepresentation) != 0) {
        NSLog(@"[LiveContainerBackupRestore] could not rename the old LCBackup folder (errno %d)", errno);
    }
}

+ (NSArray<NSString *> *)recoverAndCleanUpWithEnvironment:(LCBEnvironment *)env {
    NSMutableArray *messages = [NSMutableArray array];
    if (env.isLiveProcess) {
        return messages;
    }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *work = env.workPath;
    NSString *journal = [work stringByAppendingPathComponent:@"restore-journal.plist"];
    if ([fm fileExistsAtPath:journal]) {
        NSError *err = nil;
        [LCBRestoreEngine rollBackInterruptedRestoreWithJournal:journal error:&err];
        if (err) {
            [messages addObject:err.localizedDescription];
            return messages; // keep "previous" for manual recovery
        }
        [messages addObject:@"A restore was interrupted before it finished. Your previous LiveContainer data was put back. Close "
                            @"LiveContainer completely and open it again."];
    }
    for (NSString *leftover in @[ @"staging", @"previous" ]) {
        NSString *path = [work stringByAppendingPathComponent:leftover];
        if ([fm fileExistsAtPath:path]) {
            NSError *err = nil;
            if ([fm removeItemAtPath:path error:&err]) {
                LCBLog(@"cleanup: removed %@", leftover);
            } else {
                LCBLog(@"cleanup: could not remove %@: %@", leftover, err.localizedDescription);
            }
        }
    }
    NSString *summaryPath = [work stringByAppendingPathComponent:@"last-restore.plist"];
    NSMutableDictionary *summary = [LCBPlistObject([NSData dataWithContentsOfFile:summaryPath]) mutableCopy];
    if ([summary isKindOfClass:NSDictionary.class] && ![summary[@"shown"] boolValue]) {
        NSMutableString *text = [NSMutableString stringWithFormat:@"Restore complete: %@ apps", summary[@"apps"]];
        if ([summary[@"keychainAdded"] unsignedIntegerValue] + [summary[@"keychainPresent"] unsignedIntegerValue] + [summary[@"keychainFailed"] unsignedIntegerValue] > 0) {
            [text appendFormat:@", logins: %@ added, %@ already present", summary[@"keychainAdded"], summary[@"keychainPresent"]];
            if ([summary[@"keychainFailed"] unsignedIntegerValue] > 0) {
                [text appendFormat:@", %@ failed", summary[@"keychainFailed"]];
            }
        }
        [text appendString:@"."];
        if ([summary[@"teamChanged"] boolValue]) {
            [text appendString:@"\n\nThis LiveContainer uses a different Apple ID than the backup. Apps and tweaks are re-signed when you first open them."];
        }
        [text appendString:@"\n\nIf an app does not open, long-press it in LiveContainer, open its settings and use Force Sign."];
        for (NSString *w in summary[@"warnings"]) {
            [text appendFormat:@"\n\n%@", w];
        }
        [messages addObject:text];
        summary[@"shown"] = @YES;
        [LCBPlistData(summary) writeToFile:summaryPath atomically:YES];
    }
    return messages;
}

@end
