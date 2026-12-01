#import "QXCCContentViewController.h"
#import "QXVPNManager.h"
#import <QuartzCore/QuartzCore.h>

@interface QXCCCircleButton : UIControl
@property (nonatomic, strong) UIView *circleView;
@property (nonatomic, strong) CAGradientLayer *activeGradientLayer;
@property (nonatomic, strong) UIImageView *iconView;
@property (nonatomic, copy) NSArray<UIColor *> *activeGradientColors;
@property (nonatomic, assign) BOOL qxActive;
- (instancetype)initWithSymbolName:(NSString *)symbolName
                    gradientColors:(NSArray<UIColor *> *)gradientColors;
@end

@implementation QXCCCircleButton

- (instancetype)initWithSymbolName:(NSString *)symbolName
                    gradientColors:(NSArray<UIColor *> *)gradientColors {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _activeGradientColors = [gradientColors copy];
        self.backgroundColor = [UIColor clearColor];

        _circleView = [[UIView alloc] initWithFrame:CGRectZero];
        _circleView.userInteractionEnabled = NO;
        _circleView.clipsToBounds = YES;
        _circleView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
        _circleView.layer.borderWidth = 0.5;
        _circleView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
        [self addSubview:_circleView];

        _activeGradientLayer = [CAGradientLayer layer];
        _activeGradientLayer.startPoint = CGPointMake(0.0, 0.0);
        _activeGradientLayer.endPoint = CGPointMake(1.0, 1.0);
        _activeGradientLayer.opacity = 0.0;
        [_circleView.layer insertSublayer:_activeGradientLayer atIndex:0];
        [self _applyGradientColors];

        // Match Apple's native CCUIRoundButton (Cellular / Wi-Fi / Bluetooth) glyph weight & size
        UIImageSymbolConfiguration *symConfig = [UIImageSymbolConfiguration configurationWithPointSize:25.0
                                                                                                weight:UIImageSymbolWeightSemibold];
        UIImage *icon = [UIImage systemImageNamed:symbolName withConfiguration:symConfig];

        _iconView = [[UIImageView alloc] initWithImage:icon];
        _iconView.contentMode = UIViewContentModeScaleAspectFit;
        _iconView.tintColor = [UIColor colorWithWhite:1.0 alpha:0.88];
        _iconView.userInteractionEnabled = NO;
        [_circleView addSubview:_iconView];
    }
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];

    CGFloat w = CGRectGetWidth(self.bounds);
    CGFloat h = CGRectGetHeight(self.bounds);
    if (w <= 0.0 || h <= 0.0) return;

    // Match Apple's ~56pt Connectivity circle diameter inside ~68-70pt platter height (~81% of H)
    CGFloat diameter = round(MIN(w - 8.0, h - 12.0));
    if (diameter < 36.0) diameter = 36.0;

    self.circleView.frame = CGRectMake(floor((w - diameter) * 0.5),
                                       floor((h - diameter) * 0.5),
                                       diameter,
                                       diameter);
    self.circleView.layer.cornerRadius = diameter * 0.5;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.activeGradientLayer.frame = self.circleView.bounds;
    [CATransaction commit];

    // Match Apple's native icon-to-circle ratio (~52% of circle diameter, ~29pt inside 56pt circle)
    CGFloat iconSide = round(diameter * 0.52);
    self.iconView.frame = CGRectMake(floor((diameter - iconSide) * 0.5),
                                     floor((diameter - iconSide) * 0.5),
                                     iconSide,
                                     iconSide);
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
        self.circleView.transform = highlighted ? CGAffineTransformMakeScale(0.90, 0.90) : CGAffineTransformIdentity;
        self.alpha = highlighted ? 0.82 : 1.0;
    }];
}

- (void)_updateVisualStateAnimated:(BOOL)animated {
    void (^changes)(void) = ^{
        if (self.qxActive) {
            self.activeGradientLayer.opacity = 0.98;
            self.circleView.backgroundColor = [UIColor clearColor];
            self.circleView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.20].CGColor;
            self.iconView.tintColor = [UIColor whiteColor];
        } else {
            self.activeGradientLayer.opacity = 0.0;
            self.circleView.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.14];
            self.circleView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.08].CGColor;
            self.iconView.tintColor = [UIColor colorWithWhite:1.0 alpha:0.86];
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
@property (nonatomic, strong) QXCCCircleButton *powerButton;
@property (nonatomic, strong) QXCCCircleButton *directButton;
@property (nonatomic, strong) QXCCCircleButton *globalButton;
@property (nonatomic, strong) QXCCCircleButton *ruleButton;
@property (nonatomic, strong) NSArray<QXCCCircleButton *> *buttons;
@property (nonatomic, strong) UIImpactFeedbackGenerator *haptic;
@end

@implementation QXCCContentViewController

- (void)viewDidLoad {
    [super viewDidLoad];

    self.view.backgroundColor = [UIColor clearColor];
    self.haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];

    // 开关：苹果蓝渐变
    NSArray<UIColor *> *powerColors  = @[QXRGB(10, 132, 255), QXRGB(0, 102, 230)];
    // 直连：QX 同款金黄色渐变
    NSArray<UIColor *> *directColors = @[QXRGB(255, 196, 0), QXRGB(235, 148, 0)];
    // 全局：QX 同款蓝绿色渐变
    NSArray<UIColor *> *globalColors = @[QXRGB(38, 208, 232), QXRGB(0, 147, 209)];
    // 规则：QX 同款红 + 橙黄 + 青蓝三色炫彩渐变
    NSArray<UIColor *> *ruleColors   = @[QXRGB(245, 34, 65), QXRGB(255, 178, 0), QXRGB(24, 196, 235)];

    self.powerButton  = [[QXCCCircleButton alloc] initWithSymbolName:@"power"
                                                      gradientColors:powerColors];
    self.directButton = [[QXCCCircleButton alloc] initWithSymbolName:@"arrow.up.right"
                                                      gradientColors:directColors];
    self.globalButton = [[QXCCCircleButton alloc] initWithSymbolName:@"globe"
                                                      gradientColors:globalColors];
    self.ruleButton   = [[QXCCCircleButton alloc] initWithSymbolName:@"line.3.horizontal.decrease.circle"
                                                      gradientColors:ruleColors];

    [self.powerButton addTarget:self action:@selector(_powerTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.directButton addTarget:self action:@selector(_directTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.globalButton addTarget:self action:@selector(_globalTapped) forControlEvents:UIControlEventTouchUpInside];
    [self.ruleButton addTarget:self action:@selector(_ruleTapped) forControlEvents:UIControlEventTouchUpInside];

    self.buttons = @[self.powerButton, self.directButton, self.globalButton, self.ruleButton];
    for (QXCCCircleButton *btn in self.buttons) {
        [self.view addSubview:btn];
    }

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(_syncUI)
                                                 name:QXVPNManagerStateDidChangeNotification
                                               object:nil];

    [self _syncUI];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];

    CGFloat W = CGRectGetWidth(self.view.bounds);
    CGFloat H = CGRectGetHeight(self.view.bounds);
    if (W <= 0.0 || H <= 0.0 || self.buttons.count != 4) return;

    // Align each circular button's center X exactly with the 4 stock 1x1 columns below
    CGFloat colWidth = MIN(H, W / 4.0);
    CGFloat gap = MAX(0.0, (W - 4.0 * colWidth) / 3.0);

    for (NSUInteger i = 0; i < 4; i++) {
        CGFloat x = i * (colWidth + gap);
        self.buttons[i].frame = CGRectMake(round(x), 0.0, round(colWidth), H);
    }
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
        self.powerButton.qxActive = YES;
    } else if (isConnected) {
        self.powerButton.activeGradientColors = @[QXRGB(10, 132, 255), QXRGB(0, 102, 230)];
        self.powerButton.qxActive = YES;
    } else {
        self.powerButton.qxActive = NO;
    }

    self.directButton.qxActive = isConnected && (mode == QXRunningModeDirect);
    self.globalButton.qxActive = isConnected && (mode == QXRunningModeGlobal);
    self.ruleButton.qxActive = isConnected && (mode == QXRunningModeRule);
}

@end
