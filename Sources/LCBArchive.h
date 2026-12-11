// .lcbackup files: an Apple Archive stream inside Apple Encrypted Archive (password, scrypt,
// AES-CTR + HMAC, LZFSE compression). A Mac can read one with:
//   aea decrypt -i X.lcbackup -o X.aar -password-value 'LCBackup-v1:<password>'
//   aa extract -i X.aar -d X
// Layout: LCBackupMeta/ (manifest, settings, keychain) first, then Documents/ and LiveContainer/.

#import <Foundation/Foundation.h>

#import "LCBScanner.h"

NS_ASSUME_NONNULL_BEGIN

/// Minimum password length in characters.
static const NSUInteger LCBMinimumPasswordLength = 8;

/// YES if `password` can encrypt a backup (8+ characters, at most 244 UTF-8 bytes).
FOUNDATION_EXPORT BOOL LCBIsAcceptablePassword(NSString *password);

/// Bytes handed to Apple Encrypted Archive for `password`.
FOUNDATION_EXPORT NSData *LCBPasswordMaterial(NSString *password);

/// Called with the number of payload bytes processed so far. Return NO to cancel.
typedef BOOL (^LCBByteProgress)(uint64_t doneBytes);

@interface LCBArchive : NSObject

/// Writes a new encrypted backup. `metaEntries` are [name, NSData] pairs stored as
/// LCBackupMeta/<name> at the start of the archive, so they can be read without extracting.
/// The file at `path` is deleted if writing fails or is cancelled.
+ (BOOL)writeArchiveAtPath:(NSString *)path
                  password:(NSString *)password
               metaEntries:(NSArray<NSArray *> *)metaEntries
                   sources:(NSArray<LCBArchiveSource *> *)sources
             includeCaches:(BOOL)includeCaches
                  progress:(nullable LCBByteProgress)progress
                     error:(NSError **)error;

/// Decrypts the start of the archive and returns the LCBackupMeta entries (name -> data).
/// Fails with LCBErrorWrongPassword or LCBErrorInvalidBackup.
+ (nullable NSDictionary<NSString *, NSData *> *)readMetaAtPath:(NSString *)path
                                                       password:(NSString *)password
                                                          error:(NSError **)error;

/// Extracts Documents/ and LiveContainer/ into `directory` (which must exist and be empty).
/// LCBackupMeta and any entry outside those two roots are skipped.
+ (BOOL)extractArchiveAtPath:(NSString *)path
                    password:(NSString *)password
                 toDirectory:(NSString *)directory
                    progress:(nullable LCBByteProgress)progress
                       error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
