// Modal progress screen for a running backup or restore.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface LCBProgressViewController : UIViewController

- (instancetype)initWithTitle:(NSString *)title;

/// Thread-safe. `fraction` < 0 shows a spinner instead of a bar.
- (void)updatePhase:(NSString *)phase fraction:(double)fraction detail:(nullable NSString *)detail;

/// Thread-safe. Hides the Cancel button when NO.
- (void)setCancellable:(BOOL)cancellable;

/// YES once the user tapped Cancel. Thread-safe.
@property(atomic, readonly) BOOL cancelRequested;

@end

NS_ASSUME_NONNULL_END
