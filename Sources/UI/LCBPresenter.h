// Shows LiveContainerBackupRestore on top of whatever app it is loaded into: a three-finger long press anywhere,
// an optional floating button, and an overlay window that hosts the panel and alerts without
// touching the app's own view controllers.

#import <UIKit/UIKit.h>

#import "../LCBEnvironment.h"
#import "../LCBSettings.h"

NS_ASSUME_NONNULL_BEGIN

@interface LCBPresenter : NSObject

@property(nonatomic, readonly) LCBEnvironment *environment;
@property(nonatomic, readonly) LCBSettings *settings;

+ (instancetype)shared;

/// Installs the triggers once the app's UI is up. Call once, from the dylib constructor.
- (void)startWithEnvironment:(LCBEnvironment *)environment;

/// Opens the LiveContainerBackupRestore panel (no-op if it is already open).
- (void)showPanel;

/// Re-reads the floating-button settings and shows or hides the button.
- (void)updateFloatingButton;

/// Shows a simple alert above everything. Opens the overlay window if needed.
- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message;

/// The view controller to present pickers, alerts and progress from (inside the overlay window).
- (UIViewController *)topController;

/// Called by the panel when it is dismissed.
- (void)panelDidClose;

@end

NS_ASSUME_NONNULL_END
