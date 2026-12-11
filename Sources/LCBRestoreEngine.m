#import "LCBRestoreEngine.h"
#import "LCBCommon.h"

#include <stdlib.h>
#include <sys/stat.h>

static NSInteger gSimulatedCrashAfter = -1;

static BOOL LCBPathExists(NSString *path) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) == 0;
}

static NSString *LCBRealPath(NSString *path) {
    char buf[PATH_MAX];
    if (path && realpath(path.fileSystemRepresentation, buf)) {
        return @(buf);
    }
    return path.stringByStandardizingPath;
}

@implementation LCBSwapStep

- (NSDictionary *)dictionaryRepresentation {
    return @{
        @"target" : self.target,
        @"staged" : self.staged,
        @"previous" : self.previous,
        @"state" : @(self.state),
        @"hadOriginal" : @(self.hadOriginal)
    };
}

+ (instancetype)stepWithDictionary:(NSDictionary *)d {
    if (![d isKindOfClass:NSDictionary.class] || ![d[@"target"] isKindOfClass:NSString.class] || ![d[@"staged"] isKindOfClass:NSString.class] ||
        ![d[@"previous"] isKindOfClass:NSString.class]) {
        return nil;
    }
    LCBSwapStep *s = [LCBSwapStep new];
    s.target = d[@"target"];
    s.staged = d[@"staged"];
    s.previous = d[@"previous"];
    s.state = [d[@"state"] integerValue];
    s.hadOriginal = [d[@"hadOriginal"] boolValue];
    return s;
}

@end

@implementation LCBRestoreEngine

+ (void)setSimulatedCrashAfterSteps:(NSInteger)count {
    gSimulatedCrashAfter = count;
}

+ (NSArray<NSString *> *)sortedChildrenOf:(NSString *)path {
    NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil] ?: @[];
    return [names sortedArrayUsingSelector:@selector(compare:)];
}

+ (NSArray<LCBSwapStep *> *)planWithStaging:(NSString *)staging
                              documentsPath:(NSString *)documentsPath
                        appGroupLiveContainer:(NSString *)appGroupLiveContainer
                                previousDir:(NSString *)previousDir
                           restoreSideStore:(BOOL)restoreSideStore
                                   warnings:(NSMutableArray<NSString *> *)warnings {
    NSMutableArray<LCBSwapStep *> *steps = [NSMutableArray array];
    NSString *stagedDocs = [staging stringByAppendingPathComponent:@"Documents"];
    for (NSString *name in [self sortedChildrenOf:stagedDocs]) {
        if ([name isEqualToString:LCBWorkFolderName] || [name isEqualToString:LCBLegacyWorkFolderName]) {
            continue;
        }
        if ([name isEqualToString:@"SideStore"] && !restoreSideStore) {
            continue;
        }
        LCBSwapStep *step = [LCBSwapStep new];
        step.target = [documentsPath stringByAppendingPathComponent:name];
        step.staged = [stagedDocs stringByAppendingPathComponent:name];
        step.previous = [[previousDir stringByAppendingPathComponent:@"Documents"] stringByAppendingPathComponent:name];
        [steps addObject:step];
    }
    NSString *stagedGroup = [staging stringByAppendingPathComponent:@"LiveContainer"];
    NSArray *groupChildren = [self sortedChildrenOf:stagedGroup];
    if (groupChildren.count > 0 && !appGroupLiveContainer) {
        [warnings addObject:@"The backup contains app group data, but this LiveContainer has no app group. Apps moved to the app group "
                            @"and their app group data were not restored."];
    } else {
        for (NSString *name in groupChildren) {
            if ([name isEqualToString:@"containerLock.plist"]) {
                continue;
            }
            LCBSwapStep *step = [LCBSwapStep new];
            step.target = [appGroupLiveContainer stringByAppendingPathComponent:name];
            step.staged = [stagedGroup stringByAppendingPathComponent:name];
            step.previous = [[previousDir stringByAppendingPathComponent:@"LiveContainer"] stringByAppendingPathComponent:name];
            [steps addObject:step];
        }
    }
    return steps;
}

+ (BOOL)writeJournal:(NSArray<LCBSwapStep *> *)steps path:(NSString *)path error:(NSError **)error {
    NSMutableArray *list = [NSMutableArray array];
    for (LCBSwapStep *s in steps) {
        [list addObject:[s dictionaryRepresentation]];
    }
    NSDictionary *journal = @{@"version" : @1, @"steps" : list};
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:journal format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (!data) {
        return NO;
    }
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    return [data writeToFile:path options:NSDataWritingAtomic error:error];
}

/// Undoes steps in reverse order. Returns NO if some step could not be undone.
+ (BOOL)undoSteps:(NSArray<LCBSwapStep *> *)steps journalPath:(NSString *)journalPath {
    BOOL ok = YES;
    for (LCBSwapStep *step in steps.reverseObjectEnumerator) {
        NSError *err = nil;
        if (step.state >= 2) {
            if (LCBPathExists(step.target) && !LCBPathExists(step.staged) && !LCBMoveItem(step.target, step.staged, &err)) {
                LCBLog(@"rollback: cannot move back %@: %@", step.target, err.localizedDescription);
                ok = NO;
                continue;
            }
            step.state = 1;
            [self writeJournal:steps path:journalPath error:nil];
        }
        if (step.state >= 1) {
            if (step.hadOriginal && LCBPathExists(step.previous)) {
                if (LCBPathExists(step.target)) {
                    LCBLog(@"rollback: %@ is occupied, keeping the previous data in %@", step.target, step.previous);
                    ok = NO;
                    continue;
                }
                if (!LCBMoveItem(step.previous, step.target, &err)) {
                    LCBLog(@"rollback: cannot restore %@: %@", step.target, err.localizedDescription);
                    ok = NO;
                    continue;
                }
            }
            step.state = 0;
            [self writeJournal:steps path:journalPath error:nil];
        }
    }
    return ok;
}

+ (BOOL)executeSteps:(NSArray<LCBSwapStep *> *)steps journalPath:(NSString *)journalPath error:(NSError **)error {
    for (LCBSwapStep *step in steps) {
        step.state = 0;
        step.hadOriginal = LCBPathExists(step.target);
        if (LCBPathExists(step.previous)) {
            if (error) *error = LCBMakeError(LCBErrorGeneric, @"Old restore leftovers are in the way (%@).", step.previous);
            return NO;
        }
    }
    if (![self writeJournal:steps path:journalPath error:error]) {
        return NO;
    }
    NSInteger done = 0;
    for (LCBSwapStep *step in steps) {
        if (gSimulatedCrashAfter >= 0 && done >= gSimulatedCrashAfter) {
            if (error) *error = LCBMakeError(LCBErrorGeneric, @"simulated crash");
            return NO; // journal intentionally left behind
        }
        NSError *err = nil;
        if (step.hadOriginal) {
            if (!LCBMoveItem(step.target, step.previous, &err)) {
                [self undoSteps:steps journalPath:journalPath];
                [NSFileManager.defaultManager removeItemAtPath:journalPath error:nil];
                if (error) *error = err;
                return NO;
            }
        }
        step.state = 1;
        [self writeJournal:steps path:journalPath error:nil];
        if (!LCBMoveItem(step.staged, step.target, &err)) {
            [self undoSteps:steps journalPath:journalPath];
            [NSFileManager.defaultManager removeItemAtPath:journalPath error:nil];
            if (error) *error = err;
            return NO;
        }
        step.state = 2;
        [self writeJournal:steps path:journalPath error:nil];
        done++;
    }
    [NSFileManager.defaultManager removeItemAtPath:journalPath error:nil];
    return YES;
}

+ (BOOL)rollBackInterruptedRestoreWithJournal:(NSString *)journalPath error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfFile:journalPath];
    if (!data) {
        return NO;
    }
    NSDictionary *journal = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    NSMutableArray<LCBSwapStep *> *steps = [NSMutableArray array];
    for (NSDictionary *d in [journal isKindOfClass:NSDictionary.class] ? journal[@"steps"] : nil) {
        LCBSwapStep *step = [LCBSwapStep stepWithDictionary:d];
        if (step) [steps addObject:step];
    }
    LCBLog(@"rollback: undoing an interrupted restore (%lu steps)", (unsigned long)steps.count);
    BOOL ok = [self undoSteps:steps journalPath:journalPath];
    if (ok) {
        [NSFileManager.defaultManager removeItemAtPath:journalPath error:nil];
    } else if (error) {
        *error = LCBMakeError(LCBErrorIO, @"An interrupted restore could not be fully undone. Your previous data is in Files > "
                                          @"LiveContainer > LiveContainerBackupRestore > previous.");
    }
    return YES;
}

+ (BOOL)preserveDylib:(NSString *)dylibPath
        documentsPath:(NSString *)documentsPath
appGroupLiveContainer:(NSString *)appGroupLiveContainer
              staging:(NSString *)staging
                error:(NSError **)error {
    if (!dylibPath) {
        return YES;
    }
    NSString *real = LCBRealPath(dylibPath);
    NSArray *roots = @[
        @[ LCBRealPath([documentsPath stringByAppendingPathComponent:@"Tweaks"]), [staging stringByAppendingPathComponent:@"Documents/Tweaks"] ],
    ];
    if (appGroupLiveContainer) {
        roots = [roots arrayByAddingObject:@[
            LCBRealPath([appGroupLiveContainer stringByAppendingPathComponent:@"Tweaks"]),
            [staging stringByAppendingPathComponent:@"LiveContainer/Tweaks"]
        ]];
    }
    for (NSArray *pair in roots) {
        NSString *root = [pair[0] stringByAppendingString:@"/"];
        if (![real hasPrefix:root]) {
            continue;
        }
        NSString *relative = [real substringFromIndex:root.length];
        NSString *destination = [pair[1] stringByAppendingPathComponent:relative];
        NSFileManager *fm = NSFileManager.defaultManager;
        if (![fm createDirectoryAtPath:destination.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:error]) {
            return NO;
        }
        [fm removeItemAtPath:destination error:nil];
        // Also remove a disabled copy with the same name, which would otherwise hide this one in the Tweaks list.
        [fm removeItemAtPath:[destination stringByAppendingString:@".disabled"] error:nil];
        // A backup made before the rename may still contain the old file name next to it.
        if (![destination.lastPathComponent isEqualToString:LCBLegacyDylibName]) {
            NSString *legacy = [destination.stringByDeletingLastPathComponent stringByAppendingPathComponent:LCBLegacyDylibName];
            [fm removeItemAtPath:legacy error:nil];
            [fm removeItemAtPath:[legacy stringByAppendingString:@".disabled"] error:nil];
        }
        return [fm copyItemAtPath:real toPath:destination error:error];
    }
    return YES;
}

@end
