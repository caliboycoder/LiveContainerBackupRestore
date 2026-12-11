#import "LCBScanner.h"
#import "LCBCommon.h"

#include <fts.h>
#include <sys/stat.h>

LCBPathDecision LCBDecisionForPath(NSString *relativePath, BOOL includeCaches) {
    NSArray<NSString *> *c = [relativePath componentsSeparatedByString:@"/"];
    NSUInteger n = c.count;
    if (n >= 2 && [c[0] isEqualToString:LCBArchiveDocumentsDir] &&
        ([c[1] isEqualToString:LCBWorkFolderName] || [c[1] isEqualToString:LCBLegacyWorkFolderName])) {
        return LCBPathExclude; // this tool's own work folder
    }
    if (n == 2 && [c[0] isEqualToString:LCBArchiveAppGroupDir] && [c[1] isEqualToString:@"containerLock.plist"]) {
        return LCBPathExclude; // runtime lock of running containers
    }
    // <root>/Data/Application/<uuid>/tmp is a symlink LiveContainer recreates on every launch.
    if (n == 5 && [c[1] isEqualToString:@"Data"] && [c[2] isEqualToString:@"Application"] && [c[4] isEqualToString:@"tmp"]) {
        return LCBPathExclude;
    }
    if (!includeCaches) {
        // Keep every ".../Library/Caches" folder (apps expect it) but none of its contents.
        // App bundles are never touched.
        for (NSUInteger i = 0; i < n; i++) {
            if ([c[i].pathExtension isEqualToString:@"app"]) {
                return LCBPathInclude;
            }
            if (i >= 1 && [c[i - 1] isEqualToString:@"Library"] && [c[i] isEqualToString:@"Caches"]) {
                return i == n - 1 ? LCBPathEmptyFolder : LCBPathExclude;
            }
        }
    }
    return LCBPathInclude;
}

BOOL LCBIsRestorablePath(NSString *relativePath) {
    if (relativePath.length == 0 || [relativePath hasPrefix:@"/"]) {
        return NO;
    }
    NSArray<NSString *> *c = [relativePath componentsSeparatedByString:@"/"];
    if (![c[0] isEqualToString:LCBArchiveDocumentsDir] && ![c[0] isEqualToString:LCBArchiveAppGroupDir]) {
        return NO;
    }
    for (NSString *component in c) {
        if (component.length == 0 || [component isEqualToString:@"."] || [component isEqualToString:@".."]) {
            return NO;
        }
    }
    return YES;
}

@implementation LCBAppRecord

- (NSDictionary *)dictionaryRepresentation {
    return @{
        @"name" : self.name ?: @"",
        @"bundleID" : self.bundleID ?: @"",
        @"version" : self.version ?: @"",
        @"location" : self.location ?: @"",
        @"bundleFolder" : self.bundleFolder ?: @"",
        @"dataFolders" : self.dataFolders ?: @[],
        @"bytes" : @(self.bytes),
    };
}

+ (instancetype)recordWithDictionary:(NSDictionary *)d {
    if (![d isKindOfClass:NSDictionary.class]) {
        return nil;
    }
    LCBAppRecord *r = [LCBAppRecord new];
    r.name = [d[@"name"] isKindOfClass:NSString.class] ? d[@"name"] : @"?";
    r.bundleID = [d[@"bundleID"] isKindOfClass:NSString.class] ? d[@"bundleID"] : @"";
    r.version = [d[@"version"] isKindOfClass:NSString.class] ? d[@"version"] : @"";
    r.location = [d[@"location"] isKindOfClass:NSString.class] ? d[@"location"] : @"";
    r.bundleFolder = [d[@"bundleFolder"] isKindOfClass:NSString.class] ? d[@"bundleFolder"] : @"";
    r.dataFolders = [d[@"dataFolders"] isKindOfClass:NSArray.class] ? d[@"dataFolders"] : @[];
    r.bytes = [d[@"bytes"] isKindOfClass:NSNumber.class] ? [d[@"bytes"] unsignedLongLongValue] : 0;
    return r;
}

@end

@implementation LCBArchiveSource
+ (instancetype)sourceWithBaseDir:(NSString *)baseDir subpath:(NSString *)subpath {
    LCBArchiveSource *s = [LCBArchiveSource new];
    s.baseDir = baseDir;
    s.subpath = subpath;
    return s;
}
@end

@implementation LCBScanResult
@end

static NSString *LCBItemKey(NSArray<NSString *> *c) {
    if (c.count >= 3 && [c[1] isEqualToString:@"Applications"]) {
        return [[c subarrayWithRange:NSMakeRange(0, 3)] componentsJoinedByString:@"/"];
    }
    if (c.count >= 4 && [c[1] isEqualToString:@"Data"] && [c[2] isEqualToString:@"Application"]) {
        return [[c subarrayWithRange:NSMakeRange(0, 4)] componentsJoinedByString:@"/"];
    }
    return nil;
}

static uint64_t LCBTreeBytes(const char *path) {
    char *const roots[] = {(char *)path, NULL};
    FTS *fts = fts_open(roots, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    if (!fts) {
        return 0;
    }
    uint64_t total = 0;
    FTSENT *e;
    while ((e = fts_read(fts))) {
        if (e->fts_info == FTS_F && e->fts_statp) {
            total += (uint64_t)e->fts_statp->st_size;
        }
    }
    fts_close(fts);
    return total;
}

@implementation LCBScanner

+ (LCBScanResult *)scanSources:(NSArray<LCBArchiveSource *> *)sources
                 includeCaches:(BOOL)includeCaches
                    shouldStop:(BOOL (^)(void))shouldStop {
    LCBScanResult *result = [LCBScanResult new];
    NSMutableDictionary<NSString *, NSNumber *> *byItem = [NSMutableDictionary dictionary];
    uint64_t files = 0, bytes = 0, cacheBytes = 0;

    for (LCBArchiveSource *source in sources) {
        NSString *root = [source.baseDir stringByAppendingPathComponent:source.subpath];
        BOOL isDir = NO;
        if (![NSFileManager.defaultManager fileExistsAtPath:root isDirectory:&isDir] || !isDir) {
            continue;
        }
        const char *rootC = root.fileSystemRepresentation;
        size_t rootLen = strlen(rootC);
        char *const roots[] = {(char *)rootC, NULL};
        FTS *fts = fts_open(roots, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
        if (!fts) {
            LCBLog(@"scan: cannot open %@", root);
            continue;
        }
        FTSENT *e;
        while ((e = fts_read(fts))) {
            if (shouldStop && (files & 1023) == 0 && shouldStop()) {
                break;
            }
            if (e->fts_info == FTS_DP) {
                continue;
            }
            NSString *suffix = @(e->fts_path + rootLen);
            NSString *rel = [source.subpath stringByAppendingString:suffix];
            LCBPathDecision decision = LCBDecisionForPath(rel, includeCaches);
            if (decision == LCBPathExclude) {
                if (e->fts_info == FTS_D) {
                    fts_set(fts, e, FTS_SKIP);
                }
                continue;
            }
            if (decision == LCBPathEmptyFolder && e->fts_info == FTS_D) {
                cacheBytes += LCBTreeBytes(e->fts_path);
                fts_set(fts, e, FTS_SKIP);
                files++;
                continue;
            }
            switch (e->fts_info) {
            case FTS_F: {
                uint64_t size = e->fts_statp ? (uint64_t)e->fts_statp->st_size : 0;
                files++;
                bytes += size;
                NSString *key = LCBItemKey([rel componentsSeparatedByString:@"/"]);
                if (key) {
                    byItem[key] = @(byItem[key].unsignedLongLongValue + size);
                }
                break;
            }
            case FTS_D:
            case FTS_SL:
            case FTS_SLNONE:
                files++;
                break;
            case FTS_DNR:
            case FTS_ERR:
            case FTS_NS:
                LCBLog(@"scan: cannot read %@ (%s)", rel, strerror(e->fts_errno));
                break;
            default:
                break;
            }
        }
        fts_close(fts);
    }
    result.fileCount = files;
    result.totalBytes = bytes;
    result.bytesByItem = byItem;
    result.excludedCacheBytes = cacheBytes;
    return result;
}

+ (NSArray<LCBAppRecord *> *)appsInApplicationsFolder:(NSString *)applicationsPath
                                             location:(NSString *)location
                                        archivePrefix:(NSString *)archivePrefix
                                                 scan:(LCBScanResult *)scan {
    NSMutableArray<LCBAppRecord *> *apps = [NSMutableArray array];
    NSArray<NSString *> *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:applicationsPath error:nil];
    for (NSString *folder in [names sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)]) {
        if (![folder.pathExtension isEqualToString:@"app"]) {
            continue;
        }
        NSString *bundlePath = [applicationsPath stringByAppendingPathComponent:folder];
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"Info.plist"]];
        NSDictionary *lcInfo = [NSDictionary dictionaryWithContentsOfFile:[bundlePath stringByAppendingPathComponent:@"LCAppInfo.plist"]];
        LCBAppRecord *app = [LCBAppRecord new];
        app.bundleFolder = folder;
        app.location = location;
        NSString *name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"] ?: info[@"CFBundleExecutable"];
        app.name = [name isKindOfClass:NSString.class] && name.length ? name : folder.stringByDeletingPathExtension;
        NSString *bundleID = info[@"CFBundleIdentifier"];
        if ([lcInfo[@"doUseLCBundleId"] boolValue] && [lcInfo[@"LCOrignalBundleIdentifier"] isKindOfClass:NSString.class]) {
            bundleID = lcInfo[@"LCOrignalBundleIdentifier"];
        }
        app.bundleID = [bundleID isKindOfClass:NSString.class] ? bundleID : @"";
        NSString *version = info[@"CFBundleShortVersionString"] ?: info[@"CFBundleVersion"];
        app.version = [version isKindOfClass:NSString.class] ? version : @"";

        NSMutableOrderedSet<NSString *> *dataFolders = [NSMutableOrderedSet orderedSet];
        if ([lcInfo[@"LCDataUUID"] isKindOfClass:NSString.class]) {
            [dataFolders addObject:lcInfo[@"LCDataUUID"]];
        }
        NSArray *containers = lcInfo[@"LCContainers"];
        if ([containers isKindOfClass:NSArray.class]) {
            for (NSDictionary *container in containers) {
                if ([container isKindOfClass:NSDictionary.class] && [container[@"folderName"] isKindOfClass:NSString.class]) {
                    [dataFolders addObject:container[@"folderName"]];
                }
            }
        }
        app.dataFolders = dataFolders.array;

        uint64_t total = 0;
        if (scan) {
            total += [scan.bytesByItem[[NSString stringWithFormat:@"%@/Applications/%@", archivePrefix, folder]] unsignedLongLongValue];
            for (NSString *dataFolder in dataFolders) {
                NSString *key = [NSString stringWithFormat:@"%@/Data/Application/%@", archivePrefix, dataFolder];
                total += [scan.bytesByItem[key] unsignedLongLongValue];
            }
        }
        app.bytes = total;
        [apps addObject:app];
    }
    return apps;
}

@end
