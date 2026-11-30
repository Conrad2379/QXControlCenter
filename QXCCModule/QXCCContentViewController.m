#import "QXCCContentViewController.h"
#import "QXVPNManager.h"

@interface QXCCActionButton : UIButton
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *captionLabel;
@property (nonatomic, strong) UIColor *activeAccentColor;
@property (nonatomic, assign) BOOL qxActive;
- (instancetype)initWithTitle:(NSString *)title symbolName:(NSString *)symbolName accentColor:(UIColor *)accentColor;
@end

@implementation QXCCActionButton

- (instancetype)initWithTitle:(NSString *)title symbolName:(NSString *)symbolName accentColor:(UIColor *)accentColor {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _activeAccentColor = accentColor;
        self.layer.cornerRadius = 14.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];

        UIImageSymbolConfiguration *symConfig = [UIImageSymbolConfiguration configurationWithPointSize:18.0
                                                                                                weight:UIImageSymbolWeightSemibold];
        UIImage *icon = [UIImage systemImageNamed:symbolName withConfiguration:symConfig];

        _iconView = [[UIImageView alloc] initWithImage:icon];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.tintColor = [UIColor whiteColor];
        _iconView.userInteractionEnabled = NO;

        _captionLabel = [[UILabel alloc] init];
        _captionLabel.text = title;
        _captionLabel.font = [UIFont systemFontOfSize:11.0 weight:UIFontWeightSemibold];
        _captionLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.88];
        _captionLabel.textAlignment = NSTextAlignmentCenter;
        _captionLabel.userInteractionEnabled = NO;

        UIStackView *vStack = [[UIStackView alloc] initWithArrangedSubviews:@[_iconView, _captionLabel]];
        vStack.axis = UILayoutConstraintAxisVertical;
        vStack.alignment = UIStackViewAlignmentCenter;
        vStack.spacing = 3.0;
        vStack.userInteractionEnabled = NO;
        vStack.translatesAutoresizingMaskIntoConstraints = NO;

        [self addSubview:vStack];
        [NSLayoutConstraint activateConstraints:@[
            [vStack.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
            [vStack.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
            [vStack.leadingAnchor constraintGreaterThanOrEqualToAnchor:self.leadingAnchor constant:2.0],
            [vStack.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-2.0]
        ]];
    }
    return self;
}

- (void)setQxActive:(BOOL)qxActive {
    _qxActive = qxActive;
    [self _updateVisualStateAnimated:YES];
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.12 animations:^{
        self.transform = highlighted ? CGAffineTransformMakeScale(0.93, 0.93) : CGAffineTransformIdentity;
        self.alpha = highlighted ? 0.80 : 1.0;
    }];
}

- (void)_updateVisualStateAnimated:(BOOL)animated {
    void (^changes)(void) = ^{
        if (self.qxActive) {
            self.backgroundColor = [self.activeAccentColor colorWithAlphaComponent:0.88];
            self.iconView.tintColor = [UIColor whiteColor];
            self.captionLabel.textColor = [UIColor whiteColor];
        } else {
            self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];
            self.iconView.tintColor = [UIColor colorWithWhite:1.0 alpha:0.88];
            self.captionLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.78];
        }
    };

    if (animated) {
        [UIView animateWithDuration:0.20 animations:changes];
    } else {
        changes();
    }
}

@end

@interface QXCCContentViewController ()
@property (nonatomic, strong) UIStackView *stackView;
@property (nonatomic, strong) QXCCActionButton *powerButton;
@property (nonatomic, strong) QXCCActionButton *directButton;
@property (nonatomic, strong) QXCCActionButton *globalButton;
@property (nonatomic, strong) QXCCActionButton *ruleButton;
@property (nonatomic, strong) UIImpactFeedbackGenerator *haptic;
@end

@implementation QXCCContentViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.view.backgroundColor = [UIColor clearColor];
    self.haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];

    self.powerButton = [[QXCCActionButton alloc] initWithTitle:@"开关"
                                                    symbolName:@"power"
                                                   accentColor:[UIColor systemTealColor]];
    self.directButton = [[QXCCActionButton alloc] initWithTitle:@"直连"
                                                     symbolName:@"arrow.up.right"
                                                    accentColor:[UIColor systemGreenColor]];
    self.globalButton = [[QXCCActionButton alloc] initWithTitle:@"全局"
                                                     symbolName:@"globe"
                                                    accentColor:[UIColor systemOrangeColor]];
    self.ruleButton = [[QXCCActionButton alloc] initWithTitle:@"规则"
                                                   symbolName:@"line.3.horizontal.decrease.circle"
                                                  accentColor:[UIColor systemBlueColor]];

    [self.powerButton addTarget:self action:@selector(_powerTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.directButton addTarget:self action:@selector(_directTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.globalButton addTarget:self action:@selector(_globalTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.ruleButton addTarget:self action:@selector(_ruleTapped) forControlEvents:UIControlEventTouchUpInside];

    self.stackView = [[UIStackView alloc] initWithArrangedSubviews:@[
        self.powerButton,
        self.directButton,
        self.globalButton,
        self.ruleButton
    ]];
    self.stackView.axis = UILayoutConstraintAxisHorizontal;
    self.stackView.distribution = UIStackViewDistributionFillEqually;
    self.stackView.alignment = UIStackViewAlignmentFill;
    self.stackView.spacing = 8.0;
    self.stackView.translatesAutoresizingMaskIntoConstraints = NO;

    [self.view addSubview:self.stackView];
    [NSLayoutConstraint activateConstraints:@[
        [self.stackView.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:7.0],
        [self.stackView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor constant:-7.0],
        [self.stackView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8.0],
        [self.stackView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8.0]
    ]];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(_syncUI)
                                                 name:QXVPNManagerStateDidChangeNotification
                                               object:nil];

    [self _syncUI];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[QXVPNManager sharedManager] refreshState];
    [self _syncUI];
}

- (void)willBecomeActive {
    [[QXVPNManager sharedManager] refreshState];
    [self _syncUI];
}

- (BOOL)_canShowWhileLocked {
    return YES;
}

#pragma mark - CCUIContentModuleContentViewController

- (CGFloat)preferredExpandedContentHeight {
    return 0.0;
}

- (BOOL)providesOwnPlatter {
    return NO;
}

- (BOOL)shouldBeginTransitionToExpandedContentModule {
    return NO;
}

#pragma mark - Actions

- (void)_powerTapped {
    [self.haptic impactOccurred];
    [[QXVPNManager sharedManager] toggleVPN];
}

- (void)_directTapped {
    [self.haptic impactOccurred];
    [[QXVPNManager sharedManager] switchToMode:QXRunningModeDirect];
}

- (void)_globalTapped {
    [self.haptic impactOccurred];
    [[QXVPNManager sharedManager] switchToMode:QXRunningModeGlobal];
}

- (void)_ruleTapped {
    [self.haptic impactOccurred];
    [[QXVPNManager sharedManager] switchToMode:QXRunningModeRule];
}

#pragma mark - UI Sync

- (void)_syncUI {
    QXVPNManager *mgr = [QXVPNManager sharedManager];
    QXVPNStatus status = mgr.vpnStatus;
    QXRunningMode mode = mgr.runningMode;

    BOOL isConnected = (status == QXVPNStatusConnected);
    BOOL isConnecting = (status == QXVPNStatusConnecting || status == QXVPNStatusReasserting);

    if (isConnecting) {
        self.powerButton.activeAccentColor = [UIColor systemYellowColor];
        self.powerButton.captionLabel.text = @"连接中";
        self.powerButton.qxActive = YES;
    } else if (isConnected) {
        self.powerButton.activeAccentColor = [UIColor systemTealColor];
        self.powerButton.captionLabel.text = @"已开启";
        self.powerButton.qxActive = YES;
    } else {
        self.powerButton.activeAccentColor = [UIColor systemTealColor];
        self.powerButton.captionLabel.text = @"开关";
        self.powerButton.qxActive = NO;
    }

    self.directButton.qxActive = isConnected && (mode == QXRunningModeDirect);
    self.globalButton.qxActive = isConnected && (mode == QXRunningModeGlobal);
    self.ruleButton.qxActive = isConnected && (mode == QXRunningModeRule);
}

@end
