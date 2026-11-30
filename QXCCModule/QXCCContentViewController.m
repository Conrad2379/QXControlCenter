#import "QXCCContentViewController.h"
#import "QXVPNManager.h"
#import <QuartzCore/QuartzCore.h>

@interface QXCCActionButton : UIButton
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, strong) UILabel *captionLabel;
@property (nonatomic, strong) CAGradientLayer *activeGradientLayer;
@property (nonatomic, copy) NSArray<UIColor *> *activeGradientColors;
@property (nonatomic, assign) BOOL qxActive;
- (instancetype)initWithTitle:(NSString *)title
                   symbolName:(NSString *)symbolName
               gradientColors:(NSArray<UIColor *> *)gradientColors;
@end

@implementation QXCCActionButton

- (instancetype)initWithTitle:(NSString *)title
                   symbolName:(NSString *)symbolName
               gradientColors:(NSArray<UIColor *> *)gradientColors {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _activeGradientColors = [gradientColors copy];
        self.layer.cornerRadius = 14.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.clipsToBounds = YES;
        self.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.10];

        _activeGradientLayer = [CAGradientLayer layer];
        _activeGradientLayer.startPoint = CGPointMake(0.0, 0.0);
        _activeGradientLayer.endPoint = CGPointMake(1.0, 1.0);
        _activeGradientLayer.opacity = 0.0;
        [self.layer insertSublayer:_activeGradientLayer atIndex:0];
        [self _applyGradientColors];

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

- (void)layoutSubviews {
    [super layoutSubviews];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.activeGradientLayer.frame = self.bounds;
    [CATransaction commit];
}

- (void)setActiveGradientColors:(NSArray<UIColor *> *)activeGradientColors {
    _activeGradientColors = [activeGradientColors copy];
    [self _applyGradientColors];
}

- (void)_applyGradientColors {
    NSMutableArray *cgColors = [NSMutableArray arrayWithCapacity:self.activeGradientColors.count];
    for (UIColor *c in self.activeGradientColors) {
        [cgColors addObject:(id)c.CGColor];
    }
    self.activeGradientLayer.colors = cgColors;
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
            self.activeGradientLayer.opacity = 0.92;
            self.backgroundColor = [UIColor clearColor];
            self.iconView.tintColor = [UIColor whiteColor];
            self.captionLabel.textColor = [UIColor whiteColor];
        } else {
            self.activeGradientLayer.opacity = 0.0;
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

static UIColor *QXRGB(CGFloat r, CGFloat g, CGFloat b) {
    return [UIColor colorWithRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:1.0];
}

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

    // 开关：蓝色
    NSArray<UIColor *> *powerColors = @[QXRGB(10, 132, 255), QXRGB(0, 102, 230)];
    // 直连：黄色（对应 QX 右下角黄色风车）
    NSArray<UIColor *> *directColors = @[QXRGB(255, 196, 0), QXRGB(235, 148, 0)];
    // 全局：蓝绿色（对应 QX 右下角青蓝风车）
    NSArray<UIColor *> *globalColors = @[QXRGB(38, 208, 232), QXRGB(0, 147, 209)];
    // 规则：红 + 黄 + 青蓝三色炫彩（对应 QX 右下角彩色风车）
    NSArray<UIColor *> *ruleColors = @[QXRGB(245, 34, 65), QXRGB(255, 178, 0), QXRGB(24, 196, 235)];

    self.powerButton = [[QXCCActionButton alloc] initWithTitle:@"开关"
                                                    symbolName:@"power"
                                                gradientColors:powerColors];
    self.directButton = [[QXCCActionButton alloc] initWithTitle:@"直连"
                                                     symbolName:@"arrow.up.right"
                                                 gradientColors:directColors];
    self.globalButton = [[QXCCActionButton alloc] initWithTitle:@"全局"
                                                     symbolName:@"globe"
                                                 gradientColors:globalColors];
    self.ruleButton = [[QXCCActionButton alloc] initWithTitle:@"规则"
                                                   symbolName:@"line.3.horizontal.decrease.circle"
                                               gradientColors:ruleColors];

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
        self.powerButton.activeGradientColors = @[QXRGB(80, 175, 255), QXRGB(30, 130, 245)];
        self.powerButton.captionLabel.text = @"连接中";
        self.powerButton.qxActive = YES;
    } else if (isConnected) {
        self.powerButton.activeGradientColors = @[QXRGB(10, 132, 255), QXRGB(0, 102, 230)];
        self.powerButton.captionLabel.text = @"已开启";
        self.powerButton.qxActive = YES;
    } else {
        self.powerButton.captionLabel.text = @"开关";
        self.powerButton.qxActive = NO;
    }

    self.directButton.qxActive = isConnected && (mode == QXRunningModeDirect);
    self.globalButton.qxActive = isConnected && (mode == QXRunningModeGlobal);
    self.ruleButton.qxActive = isConnected && (mode == QXRunningModeRule);
}

@end
