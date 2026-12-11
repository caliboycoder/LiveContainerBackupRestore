#import "LCBPanelViewController.h"
#import "../LCBArchive.h"
#import "../LCBCommon.h"
#import "../LCBOperations.h"
#import "../LCBUpdater.h"
#import "LCBPresenter.h"
#import "LCBProgressViewController.h"

#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <stdlib.h>
#include <unistd.h>


typedef NS_ENUM(NSInteger, LCBSection) {
    LCBSectionStatus,
    LCBSectionBackup,
    LCBSectionRestore,
    LCBSectionApps,
    LCBSectionButton,
    LCBSectionUpdates,
    LCBSectionAbout,
    LCBSectionCount,
};

typedef NS_ENUM(NSInteger, LCBSwitchTag) {
    LCBSwitchKeychain = 1,
    LCBSwitchCaches,
    LCBSwitchButtonLC,
    LCBSwitchButtonApps,
};

typedef NS_ENUM(NSInteger, LCBPickerMode) {
    LCBPickerDestination,
    LCBPickerRestoreFile,
};

@interface LCBPanelViewController () <UIDocumentPickerDelegate>
@end

@implementation LCBPanelViewController {
    NSArray<LCBAppRecord *> *_apps;
    LCBScanResult *_scan;
    BOOL _loadingApps;
    LCBPickerMode _pickerMode;
    BOOL _busy;
    LCBRelease *_latest;
    BOOL _checkingUpdate;
    NSString *_updateError;
    BOOL _updateInstalled;
    LCBActivation _updateResult;
}

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (LCBPresenter *)presenter {
    return LCBPresenter.shared;
}

- (LCBEnvironment *)env {
    return self.presenter.environment;
}

- (LCBSettings *)settings {
    return self.presenter.settings;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"LiveContainerBackupRestore";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
    [self reloadApps];
    _latest = [LCBRelease releaseWithDictionary:self.settings.lastRelease];
    if ([LCBUpdater installedPendingRestart]) {
        // Installed in the background on this launch; the running code is still the old one.
        _updateInstalled = YES;
        _updateResult = LCBActivationInstalled;
    }
    NSDate *last = self.settings.lastUpdateCheck;
    if (!last || -last.timeIntervalSinceNow > 12 * 3600 || -last.timeIntervalSinceNow < 0) {
        [self checkForUpdates:NO];
    }
}

- (void)close {
    [self dismissViewControllerAnimated:YES
                             completion:^{
                               [LCBPresenter.shared panelDidClose];
                             }];
}

- (void)reloadApps {
    if (self.env.isLiveProcess) return;
    _loadingApps = YES;
    BOOL caches = self.settings.includeCaches;
    LCBEnvironment *env = self.env;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      LCBScanResult *scan = nil;
      NSArray *apps = [LCBOperations installedAppsInEnvironment:env includeCaches:caches scan:&scan];
      dispatch_async(dispatch_get_main_queue(), ^{
        self->_apps = apps;
        self->_scan = scan;
        self->_loadingApps = NO;
        [self.tableView reloadData];
      });
    });
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return LCBSectionCount;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (section) {
    case LCBSectionStatus:
        return self.env.isLiveProcess ? 3 : 2;
    case LCBSectionBackup:
        return 5;
    case LCBSectionRestore:
        return 1;
    case LCBSectionApps:
        return _loadingApps ? 1 : (NSInteger)_apps.count + 1;
    case LCBSectionButton:
        return 2;
    case LCBSectionUpdates:
        return (_updateInstalled || (_latest.isNewer && !_checkingUpdate)) ? 2 : 1;
    case LCBSectionAbout:
        return 3;
    }
    return 0;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    switch (section) {
    case LCBSectionBackup:
        return @"Back Up";
    case LCBSectionRestore:
        return @"Restore";
    case LCBSectionApps:
        return @"Apps in this LiveContainer";
    case LCBSectionButton:
        return @"Opening LiveContainerBackupRestore";
    case LCBSectionUpdates:
        return @"Updates";
    case LCBSectionAbout:
        return @"About";
    }
    return nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    switch (section) {
    case LCBSectionStatus:
        if (!self.env.isLiveContainerUI && !self.env.isLiveProcess) {
            return [NSString stringWithFormat:@"LiveContainerBackupRestore is running inside %@. Backups work here. For restoring, the safest place is "
                                              @"LiveContainer itself (Settings → tap the version 5 times → \"Load Tweaks to LiveContainer Itself\").",
                                              self.env.hostName];
        }
        return nil;
    case LCBSectionBackup:
        return @"The backup contains every app, its data, your tweaks and LiveContainer's settings, encrypted with your password. "
               @"Save it outside LiveContainer (iCloud Drive or another folder), because deleting LiveContainer deletes its own folder.\n\n"
               @"Logins: app sign-ins stored in the keychain, so apps stay signed in after a restore.\n"
               @"Caches: temporary files apps re-create by themselves (thumbnails, previews, downloads cache). Leaving them out keeps the "
               @"backup smaller and faster; apps refill them when used.";
    case LCBSectionRestore:
        return @"Replaces all apps, data, tweaks and LiveContainer settings with the backup. Your current certificate stays. "
               @"Built-in SideStore data stays unless you choose otherwise. LiveContainer closes when the restore is done.";
    case LCBSectionApps:
        if (_scan && _scan.excludedCacheBytes > 0 && !self.settings.includeCaches) {
            return [NSString stringWithFormat:@"Sizes before compression, without caches. Caches left out: %@.", LCBFormatBytes(_scan.excludedCacheBytes)];
        }
        return nil;
    case LCBSectionButton:
        return @"A three-finger long press (1 second) anywhere also opens LiveContainerBackupRestore.";
    case LCBSectionUpdates:
        return [NSString stringWithFormat:@"Updates come from the releases of github.com/%@. The download is checked against the release's "
                                          @"SHA-256 before it replaces the installed dylib.",
                                          LCBRepository];
    }
    return nil;
}

- (UITableViewCell *)cellWithStyle:(UITableViewCellStyle)style {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:style reuseIdentifier:nil];
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.numberOfLines = 0;
    return cell;
}

/// Title on the left, value on the right. UIListContentConfiguration moves the value below the
/// title when both do not fit side by side, so long texts never overlap.
- (UITableViewCell *)valueCell:(NSString *)title value:(NSString *)value {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *config = [UIListContentConfiguration valueCellConfiguration];
    config.text = title;
    config.secondaryText = value;
    config.prefersSideBySideTextAndSecondaryText = YES;
    config.textProperties.numberOfLines = 0;
    config.secondaryTextProperties.numberOfLines = 0;
    cell.contentConfiguration = config;
    return cell;
}

/// Title with a smaller grey line below it.
- (UITableViewCell *)subtitleCell:(NSString *)title detail:(NSString *)detail {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    UIListContentConfiguration *config = [UIListContentConfiguration subtitleCellConfiguration];
    config.text = title;
    config.secondaryText = detail;
    config.textProperties.numberOfLines = 0;
    config.secondaryTextProperties.numberOfLines = 0;
    config.secondaryTextProperties.color = UIColor.secondaryLabelColor;
    cell.contentConfiguration = config;
    return cell;
}

- (UITableViewCell *)switchCell:(NSString *)title on:(BOOL)on tag:(LCBSwitchTag)tag {
    UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleDefault];
    cell.textLabel.text = title;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    UISwitch *toggle = [UISwitch new];
    toggle.on = on;
    toggle.tag = tag;
    toggle.enabled = !_busy;
    [toggle addTarget:self action:@selector(switchChanged:) forControlEvents:UIControlEventValueChanged];
    cell.accessoryView = toggle;
    return cell;
}

- (UITableViewCell *)actionCell:(NSString *)title destructive:(BOOL)destructive {
    UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleDefault];
    cell.textLabel.text = title;
    cell.textLabel.textColor = destructive ? UIColor.systemRedColor : self.view.tintColor;
    BOOL enabled = !_busy && !self.env.isLiveProcess;
    cell.userInteractionEnabled = enabled;
    cell.textLabel.enabled = enabled;
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    LCBSettings *s = self.settings;
    switch (indexPath.section) {
    case LCBSectionStatus: {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [self valueCell:@"Running in"
                                              value:self.env.isLiveProcess ? [self.env.hostName stringByAppendingString:@" (multitask window)"] : self.env.hostName];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        if (indexPath.row == 1) {
            UITableViewCell *cell = [self valueCell:@"LiveContainer" value:self.env.lcVersion ?: @"unknown version"];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleDefault];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        {
            cell.textLabel.text = @"Backup and restore are not available in multitask windows. Close this window and open the app normally, "
                                  @"or use LiveContainer itself.";
            cell.textLabel.textColor = UIColor.systemOrangeColor;
        }
        return cell;
    }
    case LCBSectionBackup:
        switch (indexPath.row) {
        case 0:
            return [self actionCell:@"Back Up Now" destructive:NO];
        case 1: {
            UITableViewCell *cell = [self valueCell:@"Save to" value:s.destinationName ?: @"Choose a folder…"];
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            cell.userInteractionEnabled = !_busy && !self.env.isLiveProcess;
            return cell;
        }
        case 2:
            return [self switchCell:@"Include logins (keychain)" on:s.includeKeychain tag:LCBSwitchKeychain];
        case 3:
            return [self switchCell:@"Include caches" on:s.includeCaches tag:LCBSwitchCaches];
        default: {
            NSString *detail = @"Never";
            if (s.lastBackupDate) {
                NSString *when = [NSDateFormatter localizedStringFromDate:s.lastBackupDate dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle];
                detail = [NSString stringWithFormat:@"%@ · %@\n%@", when, LCBFormatBytes(s.lastBackupBytes), s.lastBackupName ?: @""];
            }
            UITableViewCell *cell = [self subtitleCell:@"Last backup" detail:detail];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        }
    case LCBSectionRestore:
        return [self actionCell:@"Restore from Backup…" destructive:YES];
    case LCBSectionApps: {
        UITableViewCell *cell;
        if (self.env.isLiveProcess) {
            cell = [self valueCell:@"Not available here" value:nil];
        } else if (_loadingApps) {
            cell = [self valueCell:@"Calculating…" value:nil];
        } else if (indexPath.row < (NSInteger)_apps.count) {
            LCBAppRecord *app = _apps[indexPath.row];
            cell = [self valueCell:app.name value:LCBFormatBytes(app.bytes)];
        } else {
            cell = [self valueCell:@"Total" value:LCBFormatBytes(_scan.totalBytes)];
            UIListContentConfiguration *config = (UIListContentConfiguration *)cell.contentConfiguration;
            config.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
            config.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
            cell.contentConfiguration = config;
        }
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    case LCBSectionButton:
        if (indexPath.row == 0) {
            return [self switchCell:@"Floating button in LiveContainer" on:s.showButtonInLiveContainer tag:LCBSwitchButtonLC];
        }
        return [self switchCell:@"Floating button in apps" on:s.showButtonInApps tag:LCBSwitchButtonApps];
    case LCBSectionUpdates:
        return [self updateCellForRow:indexPath.row];
    case LCBSectionAbout: {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [self subtitleCell:@"LiveContainerBackupRestore"
                                                detail:[@"Version " stringByAppendingString:[LCBUpdater currentVersionText]]];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            return cell;
        }
        UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleDefault];
        if (indexPath.row == 1) {
            cell.textLabel.text = @"Share log";
            cell.textLabel.textColor = self.view.tintColor;
        } else {
            cell.textLabel.text = @"Project page and help";
            cell.textLabel.textColor = self.view.tintColor;
        }
        return cell;
    }
    }
    return [self cellWithStyle:UITableViewCellStyleDefault];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (_busy) return;
    if (indexPath.section == LCBSectionBackup && indexPath.row == 0) {
        [self startBackup];
    } else if (indexPath.section == LCBSectionBackup && indexPath.row == 1) {
        [self pickDestinationThen:nil];
    } else if (indexPath.section == LCBSectionRestore) {
        [self startRestore];
    } else if (indexPath.section == LCBSectionUpdates && indexPath.row == 0) {
        [self checkForUpdates:YES];
    } else if (indexPath.section == LCBSectionUpdates && indexPath.row == 1 && !_updateInstalled) {
        [self confirmUpdate];
    } else if (indexPath.section == LCBSectionAbout && indexPath.row == 1) {
        [self shareLog:[tableView cellForRowAtIndexPath:indexPath]];
    } else if (indexPath.section == LCBSectionAbout && indexPath.row == 2) {
        NSURL *page = [NSURL URLWithString:[@"https://github.com/" stringByAppendingString:LCBRepository]];
        [UIApplication.sharedApplication openURL:page options:@{} completionHandler:nil];
    }
}

- (void)switchChanged:(UISwitch *)toggle {
    LCBSettings *s = self.settings;
    switch ((LCBSwitchTag)toggle.tag) {
    case LCBSwitchKeychain:
        s.includeKeychain = toggle.on;
        break;
    case LCBSwitchCaches:
        s.includeCaches = toggle.on;
        [s save];
        [self reloadApps];
        [self.tableView reloadData];
        return;
    case LCBSwitchButtonLC:
        s.showButtonInLiveContainer = toggle.on;
        break;
    case LCBSwitchButtonApps:
        s.showButtonInApps = toggle.on;
        break;
    }
    [s save];
    [self.presenter updateFloatingButton];
}

- (void)shareLog:(UITableViewCell *)sourceCell {
    NSString *path = LCBLogFilePath();
    if (!path || ![NSFileManager.defaultManager fileExistsAtPath:path]) {
        [self showError:@"The log is empty."];
        return;
    }
    // Share a copy so the activity sheet never holds the live log file.
    NSString *copy = [NSTemporaryDirectory() stringByAppendingPathComponent:@"LiveContainerBackupRestore-log.txt"];
    [NSFileManager.defaultManager removeItemAtPath:copy error:nil];
    [NSFileManager.defaultManager copyItemAtPath:path toPath:copy error:nil];
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[ [NSURL fileURLWithPath:copy] ] applicationActivities:nil];
    share.popoverPresentationController.sourceView = sourceCell ?: self.view;
    share.popoverPresentationController.sourceRect = sourceCell ? sourceCell.bounds : CGRectZero;
    [self present:share completion:nil];
}

#pragma mark - Updates

- (UITableViewCell *)updateCellForRow:(NSInteger)row {
    UITableViewCell *cell = [self cellWithStyle:UITableViewCellStyleSubtitle];
    if (row == 0) {
        cell.textLabel.text = _checkingUpdate ? @"Checking for Updates…" : @"Check for Updates";
        cell.textLabel.textColor = self.view.tintColor;
        cell.detailTextLabel.text = [@"This version: " stringByAppendingString:[LCBUpdater currentVersionText]];
        cell.userInteractionEnabled = !_busy && !_checkingUpdate;
        if (_checkingUpdate) {
            UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spinner startAnimating];
            cell.accessoryView = spinner;
        }
        return cell;
    }
    if (_updateInstalled) {
        cell.textLabel.text = _updateResult == LCBActivationWaitingForSignature ? @"Update downloaded" : @"Update installed";
        cell.detailTextLabel.text = _updateResult == LCBActivationWaitingForSignature
                                        ? @"It is installed after LiveContainer signs it, the next time you open an app."
                                        : @"Close LiveContainer in the app switcher and open it again to use the new version.";
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    // Found by the automatic check: a row instead of an unexpected popup.
    cell.textLabel.text = @"Update Available";
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    cell.textLabel.textColor = self.view.tintColor;
    cell.detailTextLabel.text = [LCBUpdater versionTextForRelease:_latest];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.userInteractionEnabled = !_busy;
    return cell;
}

- (void)checkForUpdates:(BOOL)userInitiated {
    if (_checkingUpdate) return;
    if (userInitiated && _updateInstalled) {
        [self showRestartPrompt:_updateResult];
        return;
    }
    _checkingUpdate = YES;
    [self.tableView reloadData];
    [LCBUpdater fetchLatestWithCompletion:^(LCBRelease *release, NSError *error) {
      dispatch_async(dispatch_get_main_queue(), ^{
        self->_checkingUpdate = NO;
        if (release) {
            self->_latest = release;
            self.settings.lastRelease = release.dictionaryRepresentation;
            self.settings.lastUpdateCheck = NSDate.date;
            [self.settings save];
        }
        [self.tableView reloadData];
        if (!userInitiated) return;
        if (!release) {
            [self updateAlert:@"Check for Updates"
                      message:[NSString stringWithFormat:@"Could not check for updates: %@", error.localizedDescription ?: @"unknown error"]];
        } else if (!release.isNewer) {
            [self updateAlert:@"Up to Date"
                      message:[NSString stringWithFormat:@"You have the latest version (%@).", [LCBUpdater currentVersionText]]];
        } else {
            [self offerUpdate:release];
        }
      });
    }];
}

- (void)updateAlert:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self present:alert completion:nil];
}

- (void)confirmUpdate {
    if (_latest.isNewer) [self offerUpdate:_latest];
}

- (void)offerUpdate:(LCBRelease *)release {
    BOOL replaceable = [LCBUpdater replaceablePathInEnvironment:self.env] != nil;
    NSMutableString *body = [NSMutableString stringWithFormat:@"New version: %@ (%@)\nThis version: %@", [LCBUpdater versionTextForRelease:release],
                                                              LCBFormatBytes((uint64_t)release.sizeBytes), [LCBUpdater currentVersionText]];
    if (release.notes.length) [body appendFormat:@"\n\n%@", release.notes];
    if (!replaceable) {
        [body appendString:@"\n\nThis copy cannot update itself. Download the new version from the release page."];
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Update Available" message:body preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    if (replaceable) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Update"
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
                                                  [weakSelf installUpdate:release];
                                                }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Release Page"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
                                              [UIApplication.sharedApplication openURL:[LCBUpdater releasesPageURL] options:@{} completionHandler:nil];
                                            }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Later" style:UIAlertActionStyleCancel handler:nil]];
    [self present:alert completion:nil];
}

- (void)showRestartPrompt:(LCBActivation)result {
    if (result == LCBActivationWaitingForSignature) {
        [self updateAlert:@"Update Downloaded"
                  message:@"LiveContainer signs the new version the next time you open an app from it, and it is installed then. "
                          @"Until that, this version keeps working. No Sign button needed."];
        return;
    }
    [self updateAlert:@"Update Installed"
              message:@"The new version is signed and ready. Close LiveContainer in the app switcher and open it again to use it."];
}

- (void)installUpdate:(LCBRelease *)release {
    LCBProgressViewController *progress = [[LCBProgressViewController alloc] initWithTitle:@"Updating LiveContainerBackupRestore"];
    [progress setCancellable:NO];
    [progress updatePhase:@"Downloading" fraction:0 detail:release.tag];
    [self setBusy:YES];
    LCBEnvironment *env = self.env;
    [self present:progress
               completion:^{
                 [LCBUpdater installRelease:release
                                environment:env
                                   progress:^(double fraction) {
                                     [progress updatePhase:@"Downloading" fraction:fraction detail:release.tag];
                                   }
                                 completion:^(LCBActivation result, NSError *error) {
                                   dispatch_async(dispatch_get_main_queue(), ^{
                                     [progress dismissViewControllerAnimated:YES
                                                                  completion:^{
                                                                    [self setBusy:NO];
                                                                    if (result == LCBActivationFailed) {
                                                                        [self showError:[NSString stringWithFormat:@"Update failed. Nothing was changed.\n\n%@",
                                                                                                                   error.localizedDescription ?: @"Unknown error"]];
                                                                        return;
                                                                    }
                                                                    self->_updateInstalled = YES;
                                                                    self->_updateResult = result;
                                                                    [self.tableView reloadData];
                                                                    [self showRestartPrompt:result];
                                                                  }];
                                   });
                                 }];
               }];
}

#pragma mark - Helpers

/// Presents once nothing else is being presented or dismissed (pickers and alerts call back
/// while their own dismissal animation is still running, and UIKit drops a presentation then).
- (void)present:(UIViewController *)vc completion:(void (^)(void))completion {
    [self present:vc completion:completion attempt:0];
}

- (void)present:(UIViewController *)vc completion:(void (^)(void))completion attempt:(int)attempt {
    UIViewController *current = self.presentedViewController;
    if ((current || self.isBeingPresented) && attempt < 40) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
          [self present:vc completion:completion attempt:attempt + 1];
        });
        return;
    }
    [self presentViewController:vc animated:YES completion:completion];
}

- (void)showError:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"LiveContainerBackupRestore" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self present:alert completion:nil];
}

- (void)setBusy:(BOOL)busy {
    _busy = busy;
    self.navigationItem.rightBarButtonItem.enabled = !busy;
    self.modalInPresentation = busy;
    UIApplication.sharedApplication.idleTimerDisabled = busy;
    [self.tableView reloadData];
}

/// Asks for a password. `confirm` adds a second field for new backups.
- (void)askPasswordWithTitle:(NSString *)title message:(NSString *)message confirm:(BOOL)confirm completion:(void (^)(NSString *password))completion {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
      field.placeholder = @"Password";
      field.secureTextEntry = YES;
      field.textContentType = confirm ? UITextContentTypeNewPassword : UITextContentTypePassword;
    }];
    if (confirm) {
        [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
          field.placeholder = @"Repeat password";
          field.secureTextEntry = YES;
          field.textContentType = UITextContentTypeNewPassword;
        }];
    }
    NSMutableArray *observers = [NSMutableArray array];
    void (^removeObservers)(void) = ^{
      for (id token in observers) [NSNotificationCenter.defaultCenter removeObserver:token];
      [observers removeAllObjects];
    };
    __weak UIAlertController *weakAlert = alert;
    UIAlertAction *ok = [UIAlertAction actionWithTitle:@"Continue"
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *action) {
                                                 removeObservers();
                                                 completion(weakAlert.textFields.firstObject.text ?: @"");
                                               }];
    ok.enabled = NO;
    __weak UIAlertAction *weakOK = ok;
    void (^validate)(void) = ^{
      NSArray<UITextField *> *fields = weakAlert.textFields;
      NSString *first = fields.firstObject.text ?: @"";
      BOOL valid = LCBIsAcceptablePassword(first);
      if (confirm) valid = valid && [first isEqualToString:fields.lastObject.text ?: @""];
      weakOK.enabled = valid;
    };
    for (UITextField *field in alert.textFields) {
        [observers addObject:[NSNotificationCenter.defaultCenter addObserverForName:UITextFieldTextDidChangeNotification
                                                                             object:field
                                                                              queue:NSOperationQueue.mainQueue
                                                                         usingBlock:^(NSNotification *note) {
                                                                           validate();
                                                                         }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:^(UIAlertAction *action) {
                                              removeObservers();
                                            }]];
    [alert addAction:ok];
    [self present:alert completion:nil];
}

- (BOOL)isInsideLiveContainer:(NSURL *)url {
    NSString *path = url.URLByResolvingSymlinksInPath.path.stringByStandardizingPath;
    NSMutableArray *roots = [NSMutableArray arrayWithObject:self.env.lcHome];
    if (self.env.appGroupPath) [roots addObject:self.env.appGroupPath];
    for (NSString *root in roots) {
        NSString *resolved = [NSURL fileURLWithPath:root].URLByResolvingSymlinksInPath.path.stringByStandardizingPath;
        if ([path isEqualToString:resolved] || [path hasPrefix:[resolved stringByAppendingString:@"/"]]) {
            return YES;
        }
    }
    return NO;
}

#pragma mark - Destination folder

static void (^gAfterDestinationPicked)(NSURL *folder);

- (void)pickDestinationThen:(void (^)(NSURL *folder))next {
    gAfterDestinationPicked = [next copy];
    _pickerMode = LCBPickerDestination;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeFolder ]];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self present:picker completion:nil];
}

/// The saved backup folder with security-scoped access started, or nil.
- (NSURL *)resolveDestination {
    NSData *bookmark = self.settings.destinationBookmark;
    if (!bookmark) return nil;
    BOOL stale = NO;
    NSError *error = nil;
    NSURL *url = [NSURL URLByResolvingBookmarkData:bookmark options:0 relativeToURL:nil bookmarkDataIsStale:&stale error:&error];
    if (!url || ![url startAccessingSecurityScopedResource]) {
        LCBLog(@"destination: bookmark not usable: %@", error.localizedDescription);
        return nil;
    }
    if (stale) {
        NSData *fresh = [url bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:nil];
        if (fresh) {
            self.settings.destinationBookmark = fresh;
            [self.settings save];
        }
    }
    return url;
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    if (_pickerMode == LCBPickerRestoreFile) {
        [self inspectBackupAt:url];
        return;
    }
    BOOL access = [url startAccessingSecurityScopedResource];
    if ([self isInsideLiveContainer:url]) {
        if (access) [url stopAccessingSecurityScopedResource];
        [self showError:@"Choose a folder outside LiveContainer, for example in iCloud Drive or On My iPhone. LiveContainer's own folder "
                        @"is deleted together with LiveContainer."];
        return;
    }
    NSError *error = nil;
    NSData *bookmark = [url bookmarkDataWithOptions:0 includingResourceValuesForKeys:nil relativeToURL:nil error:&error];
    if (access) [url stopAccessingSecurityScopedResource];
    if (!bookmark) {
        [self showError:[NSString stringWithFormat:@"This folder cannot be used: %@", error.localizedDescription]];
        return;
    }
    self.settings.destinationBookmark = bookmark;
    self.settings.destinationName = url.lastPathComponent;
    [self.settings save];
    [self.tableView reloadData];
    void (^next)(NSURL *) = gAfterDestinationPicked;
    gAfterDestinationPicked = nil;
    if (next) {
        NSURL *resolved = [self resolveDestination];
        if (resolved) next(resolved);
    }
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    gAfterDestinationPicked = nil;
}

#pragma mark - Backup

- (void)startBackup {
    NSURL *folder = [self resolveDestination];
    if (!folder) {
        __weak typeof(self) weakSelf = self;
        [self pickDestinationThen:^(NSURL *picked) {
          [weakSelf askBackupPasswordForFolder:picked];
        }];
        return;
    }
    [self askBackupPasswordForFolder:folder];
}

- (void)askBackupPasswordForFolder:(NSURL *)folder {
    __weak typeof(self) weakSelf = self;
    NSString *message = [NSString stringWithFormat:@"At least %lu characters. You need this password to restore; it cannot be recovered.",
                                                   (unsigned long)LCBMinimumPasswordLength];
    [self askPasswordWithTitle:@"Backup Password"
                       message:message
                       confirm:YES
                    completion:^(NSString *password) {
                      [weakSelf runBackupToFolder:folder password:password];
                    }];
}

- (void)runBackupToFolder:(NSURL *)folder password:(NSString *)password {
    LCBBackupRequest *request = [LCBBackupRequest new];
    request.password = password;
    request.includeCaches = self.settings.includeCaches;
    request.includeKeychain = self.settings.includeKeychain;
    LCBEnvironment *env = self.env;

    LCBProgressViewController *progress = [[LCBProgressViewController alloc] initWithTitle:@"Backing Up"];
    [self setBusy:YES];
    __block UIBackgroundTaskIdentifier task = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"LiveContainerBackupRestore"
                                                                                         expirationHandler:^{
                                                                                           [UIApplication.sharedApplication endBackgroundTask:task];
                                                                                           task = UIBackgroundTaskInvalid;
                                                                                         }];
    [self present:progress
                 completion:^{
                       dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                         __block LCBBackupResult *result = nil;
                         __block NSError *error = nil;
                         NSURL *fileURL = [NSURL fileURLWithPath:[LCBOperations uniqueBackupPathInDirectory:folder.path]];
                         NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
                         NSError *coordinationError = nil;
                         [coordinator coordinateWritingItemAtURL:fileURL
                                                         options:NSFileCoordinatorWritingForReplacing
                                                           error:&coordinationError
                                                      byAccessor:^(NSURL *newURL) {
                                                        request.destinationPath = newURL.path;
                                                        result = [LCBOperations backupWithEnvironment:env
                                                                                              request:request
                                                                                             progress:^(NSString *phase, double fraction, NSString *detail) {
                                                                                               [progress updatePhase:phase fraction:fraction detail:detail];
                                                                                             }
                                                                                            cancelled:^BOOL {
                                                                                              return progress.cancelRequested;
                                                                                            }
                                                                                                error:&error];
                                                      }];
                         if (!result && !error) error = coordinationError;
                         [folder stopAccessingSecurityScopedResource];
                         dispatch_async(dispatch_get_main_queue(), ^{
                           [progress dismissViewControllerAnimated:YES
                                                        completion:^{
                                                          [self setBusy:NO];
                                                          [self backupFinished:result error:error];
                                                        }];
                           if (task != UIBackgroundTaskInvalid) {
                               [UIApplication.sharedApplication endBackgroundTask:task];
                               task = UIBackgroundTaskInvalid;
                           }
                         });
                       });
                     }];
}

- (void)backupFinished:(LCBBackupResult *)result error:(NSError *)error {
    if (!result) {
        if (error.code != LCBErrorCancelled) {
            [self showError:[NSString stringWithFormat:@"Backup failed.\n\n%@", error.localizedDescription ?: @"Unknown error"]];
        }
        return;
    }
    LCBSettings *s = self.settings;
    s.lastBackupDate = NSDate.date;
    s.lastBackupName = result.path.lastPathComponent;
    s.lastBackupBytes = result.fileBytes;
    [s save];
    [self.tableView reloadData];

    NSMutableString *message = [NSMutableString stringWithFormat:@"%@\n%@ in %@\n\n%lu apps, %@ of data", result.path.lastPathComponent,
                                                                 LCBFormatBytes(result.fileBytes), s.destinationName ?: @"the chosen folder",
                                                                 (unsigned long)result.appCount, LCBFormatBytes(result.dataBytes)];
    if (self.settings.includeKeychain) {
        [message appendFormat:@"\n%lu logins", (unsigned long)result.keychainItems];
        if (result.keychainSkipped > 0) {
            [message appendFormat:@" (%lu protected items could not be exported)", (unsigned long)result.keychainSkipped];
        }
        if (!self.env.isLiveContainerUI && result.keychainGroups <= 1 && result.appCount > 1) {
            [message appendString:@"\n\nOnly one app's logins were readable from here. Run the backup from LiveContainer itself to include "
                                  @"every app's logins."];
        }
    }
    if (result.excludedCacheBytes > 0) {
        [message appendFormat:@"\nCaches left out: %@", LCBFormatBytes(result.excludedCacheBytes)];
    }
    [message appendString:@"\n\nKeep the password somewhere safe."];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Backup Saved" message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [self present:alert completion:nil];
}

#pragma mark - Restore

- (void)startRestore {
    _pickerMode = LCBPickerRestoreFile;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ UTTypeData, UTTypeItem ]
                                                                                                         asCopy:NO];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self present:picker completion:nil];
}

- (void)inspectBackupAt:(NSURL *)url {
    if (![url startAccessingSecurityScopedResource]) {
        LCBLog(@"restore: no security scope for %@ (may still be readable)", url.lastPathComponent);
    }
    __weak typeof(self) weakSelf = self;
    [self askPasswordWithTitle:@"Backup Password"
                       message:[NSString stringWithFormat:@"Enter the password of %@.", url.lastPathComponent]
                       confirm:NO
                    completion:^(NSString *password) {
                      [weakSelf readBackupAt:url password:password];
                    }];
}

- (void)readBackupAt:(NSURL *)url password:(NSString *)password {
    LCBProgressViewController *progress = [[LCBProgressViewController alloc] initWithTitle:@"Opening Backup"];
    [progress setCancellable:NO];
    [progress updatePhase:@"Checking password" fraction:-1 detail:url.lastPathComponent];
    [self setBusy:YES];
    [self present:progress
                 completion:^{
                       dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                         __block LCBBackupInfo *info = nil;
                         __block NSError *error = nil;
                         NSError *coordinationError = nil;
                         [[[NSFileCoordinator alloc] initWithFilePresenter:nil] coordinateReadingItemAtURL:url
                                                                                                   options:NSFileCoordinatorReadingWithoutChanges
                                                                                                     error:&coordinationError
                                                                                                byAccessor:^(NSURL *newURL) {
                                                                                                  info = [LCBOperations inspectBackupAtPath:newURL.path
                                                                                                                                   password:password
                                                                                                                                      error:&error];
                                                                                                }];
                         if (!info && !error) error = coordinationError;
                         dispatch_async(dispatch_get_main_queue(), ^{
                           [progress dismissViewControllerAnimated:YES
                                                        completion:^{
                                                          [self setBusy:NO];
                                                          if (info) {
                                                              [self confirmRestore:info url:url password:password];
                                                          } else if (error.code == LCBErrorWrongPassword) {
                                                              [self askPasswordWithTitle:@"Wrong Password"
                                                                                 message:@"Try again."
                                                                                 confirm:NO
                                                                              completion:^(NSString *again) {
                                                                                [self readBackupAt:url password:again];
                                                                              }];
                                                          } else {
                                                              [url stopAccessingSecurityScopedResource];
                                                              [self showError:error.localizedDescription ?: @"The backup could not be read."];
                                                          }
                                                        }];
                         });
                       });
                     }];
}

- (void)confirmRestore:(LCBBackupInfo *)info url:(NSURL *)url password:(NSString *)password {
    NSMutableString *m = [NSMutableString string];
    if (info.createdAt) {
        [m appendFormat:@"Made %@", [NSDateFormatter localizedStringFromDate:info.createdAt dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterShortStyle]];
    }
    if (info.sourceDevice) [m appendFormat:@" on %@", info.sourceDevice];
    if (info.sourceLCVersion.length) [m appendFormat:@"\nLiveContainer %@", info.sourceLCVersion];
    NSArray<LCBAppRecord *> *apps = info.apps;
    NSMutableArray *names = [NSMutableArray array];
    for (LCBAppRecord *app in apps) [names addObject:app.name];
    [m appendFormat:@"\n\n%lu apps: %@", (unsigned long)apps.count, [names componentsJoinedByString:@", "]];
    [m appendFormat:@"\n%@ of data, %lu logins", LCBFormatBytes(info.dataBytes), (unsigned long)info.keychainItems.count];
    [m appendString:@"\n\nEverything in this LiveContainer (apps, their data, tweaks, settings) will be replaced. Your certificate stays. "
                    @"LiveContainer closes when done; open it again afterwards."];
    if (info.sourceTeamID.length && self.env.teamID.length && ![info.sourceTeamID isEqualToString:self.env.teamID]) {
        [m appendString:@"\n\nThis backup comes from another Apple ID. Apps and tweaks are re-signed when you first open them."];
    }
    if (!self.env.isLiveContainerUI) {
        [m appendFormat:@"\n\nYou are inside %@, whose data is replaced too. Don't use it until LiveContainer has closed.", self.env.hostName];
    }
    if (info.sourceLCVersion.length && self.env.lcVersion.length && ![info.sourceLCVersion isEqualToString:self.env.lcVersion]) {
        [m appendFormat:@"\n\nThe backup is from LiveContainer %@; this is %@. It usually works, but keep the backup until you have checked your apps.",
                        info.sourceLCVersion, self.env.lcVersion];
    }

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Restore This Backup?" message:m preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"Restore"
                                              style:UIAlertActionStyleDestructive
                                            handler:^(UIAlertAction *action) {
                                              [weakSelf runRestore:info url:url password:password sideStore:NO];
                                            }]];
    if (info.hasSideStoreData) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Restore Including SideStore Data"
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(UIAlertAction *action) {
                                                  [weakSelf runRestore:info url:url password:password sideStore:YES];
                                                }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:^(UIAlertAction *action) {
                                              [url stopAccessingSecurityScopedResource];
                                            }]];
    [self present:alert completion:nil];
}

- (void)runRestore:(LCBBackupInfo *)info url:(NSURL *)url password:(NSString *)password sideStore:(BOOL)sideStore {
    LCBEnvironment *env = self.env;
    LCBProgressViewController *progress = [[LCBProgressViewController alloc] initWithTitle:@"Restoring"];
    [self setBusy:YES];
    __block UIBackgroundTaskIdentifier task = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"LiveContainerBackupRestore restore"
                                                                                         expirationHandler:^{
                                                                                           [UIApplication.sharedApplication endBackgroundTask:task];
                                                                                           task = UIBackgroundTaskInvalid;
                                                                                         }];
    [self present:progress
                 completion:^{
                       dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                         __block LCBRestoreResult *result = nil;
                         __block NSError *error = nil;
                         NSError *coordinationError = nil;
                         [[[NSFileCoordinator alloc] initWithFilePresenter:nil]
                             coordinateReadingItemAtURL:url
                                                options:NSFileCoordinatorReadingWithoutChanges
                                                  error:&coordinationError
                                             byAccessor:^(NSURL *newURL) {
                                               result = [LCBOperations restoreWithEnvironment:env
                                                                                         info:info
                                                                                         path:newURL.path
                                                                                     password:password
                                                                             restoreSideStore:sideStore
                                                                                     progress:^(NSString *phase, double fraction, NSString *detail) {
                                                                                       [progress updatePhase:phase fraction:fraction detail:detail];
                                                                                     }
                                                                                    cancelled:^BOOL {
                                                                                      return progress.cancelRequested;
                                                                                    }
                                                                                   beforeSwap:^{
                                                                                     [progress setCancellable:NO];
                                                                                   }
                                                                                        error:&error];
                                             }];
                         if (result) {
                             // The live folders now hold the backup. Quit at once: the app hosting
                             // this dylib must not write its old state into the restored data, so
                             // no atexit handlers run. The summary is shown on the next launch.
                             LCBLog(@"restore: finished, exiting");
                             _exit(0);
                         }
                         if (!error) error = coordinationError;
                         [url stopAccessingSecurityScopedResource];
                         dispatch_async(dispatch_get_main_queue(), ^{
                           [progress dismissViewControllerAnimated:YES
                                                        completion:^{
                                                          [self setBusy:NO];
                                                          if (task != UIBackgroundTaskInvalid) {
                                                              [UIApplication.sharedApplication endBackgroundTask:task];
                                                              task = UIBackgroundTaskInvalid;
                                                          }
                                                          if (error.code != LCBErrorCancelled) {
                                                              [self showError:[NSString stringWithFormat:@"Restore failed. Nothing was changed.\n\n%@",
                                                                                                         error.localizedDescription ?: @"Unknown error"]];
                                                          }
                                                        }];
                         });
                       });
                     }];
}

@end
