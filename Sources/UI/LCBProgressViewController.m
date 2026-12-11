#import "LCBProgressViewController.h"

@interface LCBProgressViewController ()
@property(atomic, readwrite) BOOL cancelRequested;
@end

@implementation LCBProgressViewController {
    NSString *_title;
    UILabel *_phaseLabel;
    UILabel *_detailLabel;
    UIProgressView *_bar;
    UIActivityIndicatorView *_spinner;
    UIButton *_cancelButton;
    CFAbsoluteTime _lastUpdate;
    // Latest state, applied in viewDidLoad if it arrives before the view exists.
    NSString *_phase;
    NSString *_detail;
    double _fraction;
    BOOL _cancellable;
}

- (instancetype)initWithTitle:(NSString *)title {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _title = [title copy];
        _phase = @"Starting…";
        _fraction = -1;
        _cancellable = YES;
        self.modalPresentationStyle = UIModalPresentationFormSheet;
        self.modalInPresentation = YES;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = _title;
    titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
    titleLabel.textAlignment = NSTextAlignmentCenter;

    _phaseLabel = [UILabel new];
    _phaseLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    _phaseLabel.textAlignment = NSTextAlignmentCenter;
    _phaseLabel.text = @"Starting…";

    _bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _bar.hidden = YES;

    _spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [_spinner startAnimating];

    _detailLabel = [UILabel new];
    _detailLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    _detailLabel.textColor = UIColor.secondaryLabelColor;
    _detailLabel.textAlignment = NSTextAlignmentCenter;
    _detailLabel.numberOfLines = 0;

    UILabel *hint = [UILabel new];
    hint.text = @"Keep LiveContainer open and the screen on until this finishes.";
    hint.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    hint.textColor = UIColor.secondaryLabelColor;
    hint.textAlignment = NSTextAlignmentCenter;
    hint.numberOfLines = 0;

    _cancelButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_cancelButton setTitle:@"Cancel" forState:UIControlStateNormal];
    _cancelButton.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    [_cancelButton addTarget:self action:@selector(cancelTapped) forControlEvents:UIControlEventTouchUpInside];

    [self applyState];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[ titleLabel, _phaseLabel, _spinner, _bar, _detailLabel, hint, _cancelButton ]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.alignment = UIStackViewAlignmentFill;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.leadingAnchor constant:8],
        [stack.trailingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.trailingAnchor constant:-8],
        [stack.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor],
    ]];
}

- (void)applyState {
    _phaseLabel.text = _phase;
    _detailLabel.text = _detail;
    BOOL determinate = _fraction >= 0;
    _bar.hidden = !determinate;
    _spinner.hidden = determinate;
    if (determinate) {
        [_bar setProgress:(float)_fraction animated:NO];
    } else {
        [_spinner startAnimating];
    }
    _cancelButton.hidden = !_cancellable;
}

- (void)cancelTapped {
    self.cancelRequested = YES;
    _cancelButton.enabled = NO;
    [_cancelButton setTitle:@"Cancelling…" forState:UIControlStateNormal];
}

- (void)updatePhase:(NSString *)phase fraction:(double)fraction detail:(NSString *)detail {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    @synchronized(self) {
        // At most ~10 UI updates per second; phase changes always go through.
        if (fraction >= 0 && fraction < 1 && now - _lastUpdate < 0.1) {
            return;
        }
        _lastUpdate = now;
    }
    NSString *phaseCopy = [phase copy], *detailCopy = [detail copy];
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_phase = phaseCopy;
      self->_detail = detailCopy;
      self->_fraction = fraction;
      if (self.isViewLoaded) [self applyState];
    });
}

- (void)setCancellable:(BOOL)cancellable {
    dispatch_async(dispatch_get_main_queue(), ^{
      self->_cancellable = cancellable;
      if (self.isViewLoaded) [self applyState];
    });
}

@end
