#import "LCBSigning.h"
#import "LCBCommon.h"

#import <objc/message.h>
#include <errno.h>
#include <fcntl.h>
#include <mach-o/fat.h>
#include <mach-o/loader.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

// LiveContainer's signer (LiveContainerSwiftUI/Utilities/LCUtils.m), present in the UI process.
@interface NSObject (LCBSigningLCUtils)
// LiveContainer nightly / source after Jan 2026 (codesign/CodeSigner.m)
+ (NSProgress *)signFilesWithURLs:(NSArray<NSURL *> *)urls completionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
// LiveContainer 3.8.x releases (ZSign)
+ (NSProgress *)signFilesWithZSignWithURLs:(NSArray<NSURL *> *)urls completionHandler:(void (^)(BOOL success, NSError *error))completionHandler;
+ (NSData *)certificateData;
@end

@interface NSObject (LCBSigningLCSharedUtils)
+ (NSString *)certificatePassword;
@end

/// Offset of the arm64 slice in a thin or fat Mach-O, or -1.
static off_t LCBArm64SliceOffset(const uint8_t *bytes, size_t size) {
    if (size < sizeof(struct mach_header_64)) return -1;
    uint32_t magic = *(const uint32_t *)bytes;
    if (magic == MH_MAGIC_64) {
        return ((const struct mach_header_64 *)bytes)->cputype == CPU_TYPE_ARM64 ? 0 : -1;
    }
    if (magic != FAT_CIGAM && magic != FAT_MAGIC) return -1;
    const struct fat_header *fat = (const struct fat_header *)bytes;
    uint32_t count = OSSwapBigToHostInt32(fat->nfat_arch);
    if (count > 32 || sizeof(struct fat_header) + count * sizeof(struct fat_arch) > size) return -1;
    const struct fat_arch *archs = (const struct fat_arch *)(fat + 1);
    for (uint32_t i = 0; i < count; i++) {
        if ((cpu_type_t)OSSwapBigToHostInt32((uint32_t)archs[i].cputype) == CPU_TYPE_ARM64) {
            return (off_t)OSSwapBigToHostInt32(archs[i].offset);
        }
    }
    return -1;
}

@implementation LCBSigning

+ (BOOL)isLoadable:(NSString *)path message:(NSString **)message {
    int fd = open(path.fileSystemRepresentation, O_RDONLY);
    if (fd < 0) {
        if (message) *message = @"cannot open the file";
        return NO;
    }
    struct stat st;
    BOOL ok = NO;
    NSString *reason = @"not an arm64 Mach-O file";
    if (fstat(fd, &st) == 0 && st.st_size > (off_t)sizeof(struct mach_header_64)) {
        void *map = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
        if (map != MAP_FAILED) {
            off_t slice = LCBArm64SliceOffset(map, (size_t)st.st_size);
            if (slice >= 0 && slice + (off_t)sizeof(struct mach_header_64) <= st.st_size) {
                const struct mach_header_64 *header = (const struct mach_header_64 *)((const uint8_t *)map + slice);
                const struct linkedit_data_command *signature = NULL;
                const uint8_t *cursor = (const uint8_t *)(header + 1);
                const uint8_t *end = (const uint8_t *)map + st.st_size;
                for (uint32_t i = 0; i < header->ncmds && cursor + sizeof(struct load_command) <= end; i++) {
                    const struct load_command *lc = (const struct load_command *)cursor;
                    if (lc->cmdsize < sizeof(struct load_command)) break;
                    if (lc->cmd == LC_CODE_SIGNATURE) {
                        signature = (const struct linkedit_data_command *)lc;
                        break;
                    }
                    cursor += lc->cmdsize;
                }
                if (!signature) {
                    reason = @"the file has no code signature";
                } else {
                    fsignatures_t sig = {0};
                    sig.fs_file_start = slice;
                    sig.fs_blob_start = (void *)(uintptr_t)signature->dataoff;
                    sig.fs_blob_size = signature->datasize;
                    if (fcntl(fd, F_ADDFILESIGS_RETURN, &sig) == -1) {
                        reason = [NSString stringWithFormat:@"code signature invalid (%s)", strerror(errno)];
                    } else {
                        char buffer[512] = {0};
                        fchecklv_t check = {0};
                        check.lv_file_start = slice;
                        check.lv_error_message_size = sizeof(buffer);
                        check.lv_error_message = buffer;
                        if (fcntl(fd, F_CHECK_LV, &check) == 0) {
                            ok = YES;
                            reason = nil;
                        } else {
                            reason = buffer[0] ? @(buffer) : @"not signed with LiveContainer's certificate";
                        }
                    }
                }
            }
            munmap(map, (size_t)st.st_size);
        }
    }
    close(fd);
    if (message) *message = reason;
    return ok;
}

/// The signing method this LiveContainer version has, or NULL.
+ (SEL)signSelector {
    Class utils = NSClassFromString(@"LCUtils");
    if ([utils respondsToSelector:@selector(signFilesWithURLs:completionHandler:)]) return @selector(signFilesWithURLs:completionHandler:);
    if ([utils respondsToSelector:@selector(signFilesWithZSignWithURLs:completionHandler:)]) return @selector(signFilesWithZSignWithURLs:completionHandler:);
    return NULL;
}

+ (BOOL)canSign {
    Class utils = NSClassFromString(@"LCUtils");
    Class shared = NSClassFromString(@"LCSharedUtils");
    if (![self signSelector]) return NO;
    if ([utils respondsToSelector:@selector(certificateData)] && ![utils certificateData]) return NO;
    if ([shared respondsToSelector:@selector(certificatePassword)] && ![shared certificatePassword]) return NO;
    return YES;
}

+ (BOOL)signFiles:(NSArray<NSString *> *)paths error:(NSError **)error {
    if (paths.count == 0) return YES;
    SEL selector = [self signSelector];
    if (!selector || ![self canSign]) {
        if (error) *error = LCBMakeError(LCBErrorUnsupported, @"LiveContainer's signer is not available here.");
        return NO;
    }
    // Sign fresh copies and rename them over the originals. The kernel caches a file's signature
    // per inode (the check in isLoadable registers it), so a file signed in place could keep
    // failing; a new inode starts clean. LiveContainer's own signer does the same.
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSURL *> *copies = [NSMutableArray array];
    NSMutableArray<NSString *> *folders = [NSMutableArray array];
    for (NSString *path in paths) {
        NSString *folder = [path.stringByDeletingLastPathComponent
            stringByAppendingPathComponent:[@".lcb-sign-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        NSString *copy = [folder stringByAppendingPathComponent:path.lastPathComponent];
        NSError *copyError = nil;
        if (![fm createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:nil error:&copyError] ||
            ![fm copyItemAtPath:path toPath:copy error:&copyError]) {
            for (NSString *f in folders) [fm removeItemAtPath:f error:nil];
            [fm removeItemAtPath:folder error:nil];
            if (error) *error = copyError;
            return NO;
        }
        [folders addObject:folder];
        [copies addObject:[NSURL fileURLWithPath:copy]];
    }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block BOOL ok = NO;
    __block NSError *signError = nil;
    NSProgress *(*send)(id, SEL, NSArray *, void (^)(BOOL, NSError *)) = (void *)objc_msgSend;
    send(NSClassFromString(@"LCUtils"), selector, copies, ^(BOOL success, NSError *err) {
      ok = success;
      signError = err;
      dispatch_semaphore_signal(done);
    });
    BOOL timedOut = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 180 * NSEC_PER_SEC)) != 0;
    if (ok && !timedOut) {
        for (NSUInteger k = 0; k < paths.count; k++) {
            if (rename(copies[k].path.fileSystemRepresentation, paths[k].fileSystemRepresentation) != 0) {
                ok = NO;
                signError = LCBPOSIXError(errno, [NSString stringWithFormat:@"Replacing %@", paths[k].lastPathComponent]);
                break;
            }
        }
    }
    for (NSString *f in folders) [fm removeItemAtPath:f error:nil];
    if (timedOut) {
        if (error) *error = LCBMakeError(LCBErrorGeneric, @"Signing timed out.");
        return NO;
    }
    if (!ok) {
        LCBLog(@"signing: failed with %@: %@", NSStringFromSelector(selector), signError.localizedDescription);
        if (error) *error = signError ?: LCBMakeError(LCBErrorGeneric, @"Signing failed.");
    } else {
        LCBLog(@"signing: signed %lu files with %@", (unsigned long)paths.count, NSStringFromSelector(selector));
    }
    return ok;
}

+ (BOOL)makeLoadable:(NSString *)path error:(NSError **)error {
    NSString *reason = nil;
    if ([self isLoadable:path message:&reason]) return YES;
    LCBLog(@"signing: %@ is not loadable yet (%@)", path.lastPathComponent, reason);
    if (![self signFiles:@[ path ] error:error]) return NO;
    if (![self isLoadable:path message:&reason]) {
        if (error) *error = LCBMakeError(LCBErrorGeneric, @"The signed file still does not load: %@", reason ?: @"unknown reason");
        return NO;
    }
    return YES;
}

+ (NSArray<NSString *> *)unloadableTweaksInFolder:(NSString *)folder {
    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSDirectoryEnumerator<NSString *> *e = [fm enumeratorAtPath:folder];
    for (NSString *relative in e) {
        NSString *name = relative.lastPathComponent;
        NSString *base = [name hasSuffix:@".disabled"] ? [name substringToIndex:name.length - 9] : name;
        NSString *full = [folder stringByAppendingPathComponent:relative];
        NSDictionary *attrs = e.fileAttributes;
        NSString *type = attrs[NSFileType];
        NSString *binary = nil;
        if ([type isEqualToString:NSFileTypeDirectory] && [base.pathExtension isEqualToString:@"framework"]) {
            NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:[full stringByAppendingPathComponent:@"Info.plist"]];
            if ([info[@"CFBundleExecutable"] isKindOfClass:NSString.class]) {
                binary = [full stringByAppendingPathComponent:info[@"CFBundleExecutable"]];
            }
            [e skipDescendants];
        } else if ([type isEqualToString:NSFileTypeRegular] && [base.pathExtension isEqualToString:@"dylib"]) {
            binary = full;
        }
        if (binary && ![self isLoadable:binary message:nil]) {
            [result addObject:binary];
        }
    }
    return result;
}

@end
