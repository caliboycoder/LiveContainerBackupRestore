// What goes into a backup: exclusion rules, size scan and the list of installed guest apps.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, LCBPathDecision) {
    /// Archive the entry (and, for folders, everything below it).
    LCBPathInclude = 0,
    /// Leave the entry out completely.
    LCBPathExclude = 1,
    /// Archive the folder itself; its contents get LCBPathExclude (guest caches).
    LCBPathEmptyFolder = 2,
};

/// Decides what happens with an entry. `relativePath` is relative to the archive root, for example
/// "Documents/Data/Application/<uuid>/Library/Caches" or "LiveContainer/containerLock.plist".
FOUNDATION_EXPORT LCBPathDecision LCBDecisionForPath(NSString *relativePath, BOOL includeCaches);

/// YES for paths that may be extracted during a restore: "Documents", "LiveContainer" and
/// anything below them, without "." or ".." components or absolute paths.
FOUNDATION_EXPORT BOOL LCBIsRestorablePath(NSString *relativePath);

/// One installed guest app.
@interface LCBAppRecord : NSObject
@property(nonatomic, copy) NSString *name;
@property(nonatomic, copy) NSString *bundleID;
@property(nonatomic, copy) NSString *version;
/// "private" (Documents/Applications) or "shared" (app group).
@property(nonatomic, copy) NSString *location;
@property(nonatomic, copy) NSString *bundleFolder;
@property(nonatomic, copy) NSArray<NSString *> *dataFolders;
@property(nonatomic) uint64_t bytes;
- (NSDictionary *)dictionaryRepresentation;
+ (nullable instancetype)recordWithDictionary:(NSDictionary *)dictionary;
@end

/// One folder tree that goes into the archive: `baseDir/subpath`, stored as `subpath/...`.
@interface LCBArchiveSource : NSObject
@property(nonatomic, copy) NSString *baseDir;
@property(nonatomic, copy) NSString *subpath;
+ (instancetype)sourceWithBaseDir:(NSString *)baseDir subpath:(NSString *)subpath;
@end

@interface LCBScanResult : NSObject
@property(nonatomic) uint64_t fileCount;
@property(nonatomic) uint64_t totalBytes;
/// Bytes per app bundle folder ("Documents/Applications/X.app") and data folder
/// ("Documents/Data/Application/<uuid>"), after exclusions.
@property(nonatomic, copy) NSDictionary<NSString *, NSNumber *> *bytesByItem;
@property(nonatomic) uint64_t excludedCacheBytes;
@end

@interface LCBScanner : NSObject

/// Walks the sources without following symlinks and applies LCBDecisionForPath.
+ (LCBScanResult *)scanSources:(NSArray<LCBArchiveSource *> *)sources
                 includeCaches:(BOOL)includeCaches
                    shouldStop:(nullable BOOL (^)(void))shouldStop;

/// Reads Info.plist and LCAppInfo.plist of every app in `applicationsPath`.
+ (NSArray<LCBAppRecord *> *)appsInApplicationsFolder:(NSString *)applicationsPath
                                             location:(NSString *)location
                                        archivePrefix:(NSString *)archivePrefix
                                                 scan:(nullable LCBScanResult *)scan;

@end

NS_ASSUME_NONNULL_END
