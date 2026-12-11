#import "LCBPresenter.h"
#import "../LCBCommon.h"
#import "../LCBOperations.h"
#import "../LCBUpdater.h"
#import "LCBPanelViewController.h"

#import <objc/runtime.h>

static const void *LCBGestureKey = &LCBGestureKey;

static UIWindowScene *LCBActiveWindowScene(void) {
    UIWindowScene *fallback = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) {
            continue;
        }
        if (scene.activationState == UISceneActivationStateForegroundActive) {
            return (UIWindowScene *)scene;
        }
        if (!fallback) {
            fallback = (UIWindowScene *)scene;
        }
    }
    return fallback;
}

#pragma mark - Overlay window

/// Full-screen window above the app, only visible while the panel or an alert is shown.
@interface LCBOverlayWindow : UIWindow
@end
@implementation LCBOverlayWindow
// Touches on the empty transparent root pass through to the app, so a leftover overlay can
// never block it.
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    return (hit == self || hit == self.rootViewController.view) ? nil : hit;
}
@end

@interface LCBOverlayRootViewController : UIViewController
@end
@implementation LCBOverlayRootViewController
- (void)loadView {
    self.view = [UIView new];
    self.view.backgroundColor = UIColor.clearColor;
}
@end

#pragma mark - Floating button

/// Small window that only covers the button, so it never changes the app's status bar or rotation.
@interface LCBButtonWindow : UIWindow
@end
@implementation LCBButtonWindow
@end

@interface LCBButtonViewController : UIViewController
@property(nonatomic, copy) void (^onTap)(void);
@property(nonatomic, copy) void (^onMoved)(CGPoint center);
@end

@implementation LCBButtonViewController

- (void)loadView {
    UIView *root = [UIView new];
    root.backgroundColor = UIColor.clearColor;

    // Solid blue disc with the Time Machine style "backup" symbol (clock with a circular arrow).
    UIButton *button = [UIButton buttonWithType:UIButtonTypeCustom];
    button.frame = CGRectMake(4, 4, 48, 48);
    button.backgroundColor = UIColor.systemBlueColor;
    button.tintColor = UIColor.whiteColor;
    button.layer.cornerRadius = 24;
    button.layer.borderWidth = 1.5;
    button.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.85].CGColor;
    button.layer.shadowColor = UIColor.blackColor.CGColor;
    button.layer.shadowOpacity = 0.3;
    button.layer.shadowRadius = 4;
    button.layer.shadowOffset = CGSizeMake(0, 2);
    UIImageSymbolConfiguration *config = [UIImageSymbolConfiguration configurationWithPointSize:23 weight:UIImageSymbolWeightBold];
    UIImage *icon = [UIImage systemImageNamed:@"clock.arrow.circlepath" withConfiguration:config];
    [button setImage:[icon imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate] forState:UIControlStateNormal];
    button.accessibilityLabel = @"LiveContainerBackupRestore: back up or restore LiveContainer";
    [button addTarget:self action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
    [root addSubview:button];

    UIPanGestureRecognizer *pan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panned:)];
    [button addGestureRecognizer:pan];
    self.view = root;
}

- (void)tapped {
    if (self.onTap) self.onTap();
}

- (void)panned:(UIPanGestureRecognizer *)pan {
    UIWindow *window = self.view.window;
    if (!window || !window.windowScene) return;
    // The window moves with the finger, so track the finger in scene coordinates.
    id<UICoordinateSpace> space = window.windowScene.coordinateSpace;
    CGPoint center = [window convertPoint:[pan locationInView:window] toCoordinateSpace:space];
    CGRect bounds = space.bounds;
    center.x = MIN(MAX(center.x, 28), bounds.size.width - 28);
    center.y = MIN(MAX(center.y, 48), bounds.size.height - 40);
    window.center = center;
    if (pan.state == UIGestureRecognizerStateEnded && self.onMoved) {
        self.onMoved(center);
    }
}

@end

#pragma mark - Presenter

@interface LCBPresenter () <UIGestureRecognizerDelegate, UIAdaptivePresentationControllerDelegate>
@end

@implementation LCBPresenter {
    LCBOverlayWindow *_overlay;
    LCBButtonWindow *_buttonWindow;
    UIWindow *_previousKeyWindow;
    UINavigationController *_panel;
    NSMutableArray<NSString *> *_pendingMessages;
    BOOL _started;
}

+ (instancetype)shared {
    static LCBPresenter *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      shared = [LCBPresenter new];
    });
    return shared;
}

- (void)startWithEnvironment:(LCBEnvironment *)environment {
    if (_started) return;
    _started = YES;
    _environment = environment;
    _settings = [[LCBSettings alloc] initWithPath:[environment.workPath stringByAppendingPathComponent:@"settings.plist"]];
    _pendingMessages = [NSMutableArray array];

    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[
             UISceneDidActivateNotification, UIApplicationDidBecomeActiveNotification, UIWindowDidBecomeKeyNotification,
             UIDeviceOrientationDidChangeNotification
         ]) {
        [nc addObserver:self selector:@selector(uiDidChange:) name:name object:nil];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
      [self uiDidChange:nil];
    });

    if (!environment.isLiveProcess) {
        // Undo an interrupted restore / remove leftovers, off the main thread.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
          NSMutableArray<NSString *> *messages = [[LCBOperations recoverAndCleanUpWithEnvironment:environment] mutableCopy];
          // An update downloaded inside an app waits until LiveContainer has signed it.
          if ([LCBUpdater activatePendingUpdateInEnvironment:environment] == LCBActivationInstalled) {
              [messages addObject:@"An update of LiveContainerBackupRestore is signed and installed. Close LiveContainer in the app switcher "
                                  @"and open it again to use it."];
          }
          if (messages.count == 0) return;
          dispatch_async(dispatch_get_main_queue(), ^{
            [self->_pendingMessages addObjectsFromArray:messages];
            [self flushMessages];
          });
        });
    }
}

- (void)uiDidChange:(NSNotification *)note {
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive && note == nil) {
        return;
    }
    [self attachGestureToWindows];
    [self updateFloatingButton];
    [self flushMessages];
}

- (void)flushMessages {
    if (_pendingMessages.count == 0 || UIApplication.sharedApplication.applicationState != UIApplicationStateActive || !LCBActiveWindowScene()) {
        return;
    }
    NSString *message = _pendingMessages.firstObject;
    [_pendingMessages removeObjectAtIndex:0];
    [self showAlertWithTitle:@"LiveContainerBackupRestore" message:message];
}

#pragma mark Gesture

- (void)attachGestureToWindows {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if ([window isKindOfClass:LCBOverlayWindow.class] || [window isKindOfClass:LCBButtonWindow.class] ||
                objc_getAssociatedObject(window, LCBGestureKey)) {
                continue;
            }
            UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(longPressed:)];
            press.numberOfTouchesRequired = 3;
            press.minimumPressDuration = 1.0;
            press.cancelsTouchesInView = NO;
            press.delaysTouchesBegan = NO;
            press.delaysTouchesEnded = NO;
            press.delegate = self;
            [window addGestureRecognizer:press];
            objc_setAssociatedObject(window, LCBGestureKey, press, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
}

- (void)longPressed:(UILongPressGestureRecognizer *)press {
    if (press.state == UIGestureRecognizerStateBegan) {
        [self showPanel];
    }
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

#pragma mark Floating button

- (BOOL)wantsFloatingButton {
    if (self.environment.isLiveContainerUI) {
        return self.settings.showButtonInLiveContainer;
    }
    return self.settings.showButtonInApps;
}

- (void)positionButton {
    UIWindowScene *scene = _buttonWindow.windowScene;
    if (!scene) return;
    CGRect bounds = scene.coordinateSpace.bounds;
    double fx = self.settings.buttonX >= 0 ? self.settings.buttonX : 0.88;
    double fy = self.settings.buttonY >= 0 ? self.settings.buttonY : 0.72;
    _buttonWindow.frame = CGRectMake(0, 0, 56, 56);
    _buttonWindow.center = CGPointMake(MIN(MAX(fx * bounds.size.width, 28), bounds.size.width - 28),
                                       MIN(MAX(fy * bounds.size.height, 48), bounds.size.height - 40));
}

- (void)updateFloatingButton {
    if (![self wantsFloatingButton]) {
        _buttonWindow.hidden = YES;
        _buttonWindow = nil;
        return;
    }
    UIWindowScene *scene = LCBActiveWindowScene();
    if (!scene) return;
    if (_buttonWindow && _buttonWindow.windowScene == scene) {
        [self positionButton]; // keeps it on screen after rotation
        _buttonWindow.hidden = NO;
        return;
    }
    _buttonWindow.hidden = YES;
    LCBButtonWindow *window = [[LCBButtonWindow alloc] initWithWindowScene:scene];
    window.windowLevel = UIWindowLevelNormal + 20;
    window.backgroundColor = UIColor.clearColor;
    LCBButtonViewController *vc = [LCBButtonViewController new];
    __weak typeof(self) weakSelf = self;
    vc.onTap = ^{
      [weakSelf showPanel];
    };
    vc.onMoved = ^(CGPoint center) {
      CGRect bounds = scene.coordinateSpace.bounds;
      weakSelf.settings.buttonX = center.x / MAX(bounds.size.width, 1);
      weakSelf.settings.buttonY = center.y / MAX(bounds.size.height, 1);
      [weakSelf.settings save];
    };
    window.rootViewController = vc;
    _buttonWindow = window;
    [self positionButton];
    window.hidden = NO;
}

#pragma mark Overlay

- (UIViewController *)topController {
    if (!_overlay) {
        UIWindowScene *scene = LCBActiveWindowScene();
        _previousKeyWindow = nil;
        for (UIWindow *w in scene.windows) {
            if (w.isKeyWindow) _previousKeyWindow = w;
        }
        _overlay = scene ? [[LCBOverlayWindow alloc] initWithWindowScene:scene] : [[LCBOverlayWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
        _overlay.windowLevel = UIWindowLevelAlert + 10;
        _overlay.backgroundColor = UIColor.clearColor;
        _overlay.rootViewController = [LCBOverlayRootViewController new];
    }
    if (_overlay.hidden || !_overlay.isKeyWindow) {
        [_overlay makeKeyAndVisible];
    }
    UIViewController *top = _overlay.rootViewController;
    while (top.presentedViewController && !top.presentedViewController.isBeingDismissed) {
        top = top.presentedViewController;
    }
    return top;
}

- (void)hideOverlayIfIdle {
    UIViewController *presented = _overlay.rootViewController.presentedViewController;
    if (!_overlay || (presented && !presented.isBeingDismissed)) {
        return;
    }
    _overlay.hidden = YES;
    _overlay = nil;
    [_previousKeyWindow makeKeyWindow];
    _previousKeyWindow = nil;
}

- (void)showPanel {
    if (_panel) {
        return;
    }
    LCBPanelViewController *panelVC = [LCBPanelViewController new];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:panelVC];
    nav.modalPresentationStyle = UIModalPresentationFormSheet;
    nav.presentationController.delegate = self;
    _panel = nav;
    [[self topController] presentViewController:nav animated:YES completion:nil];
}

- (void)panelDidClose {
    _panel = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      [self hideOverlayIfIdle];
      [self flushMessages];
    });
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    [self panelDidClose];
}

- (void)showAlertWithTitle:(NSString *)title message:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:message preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"OK"
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
                                              dispatch_async(dispatch_get_main_queue(), ^{
                                                [weakSelf hideOverlayIfIdle];
                                                [weakSelf flushMessages];
                                              });
                                            }]];
    [[self topController] presentViewController:alert animated:YES completion:nil];
}

@end
