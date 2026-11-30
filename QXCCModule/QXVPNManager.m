#import "QXVPNManager.h"
#import <dlfcn.h>
#import <uuid/uuid.h>

NSString *const QXVPNManagerStateDidChangeNotification = @"QXVPNManagerStateDidChangeNotification";

static NSString *const kQXBundleIdentifier = @"com.crossutility.quantumult-x";

// Darwin notification names shared with QXTunnelHook
static CFStringRef const kQXCmdDirect = CFSTR("com.conrad2379.qxcc.cmd.direct");
static CFStringRef const kQXCmdGlobal = CFSTR("com.conrad2379.qxcc.cmd.proxy");
static CFStringRef const kQXCmdRule   = CFSTR("com.conrad2379.qxcc.cmd.filter");
static CFStringRef const kQXCmdQuery  = CFSTR("com.conrad2379.qxcc.cmd.query");

static CFStringRef const kQXStateDirect = CFSTR("com.conrad2379.qxcc.state.direct");
static CFStringRef const kQXStateGlobal = CFSTR("com.conrad2379.qxcc.state.proxy");
static CFStringRef const kQXStateRule   = CFSTR("com.conrad2379.qxcc.state.filter");

typedef void *ne_session_t;
typedef ne_session_t (*ne_session_create_fn)(uuid_t serviceID, int sessionConfigType);
typedef void (*ne_session_start_fn)(ne_session_t session);
typedef void (*ne_session_stop_fn)(ne_session_t session);
typedef void (*ne_session_release_fn)(ne_session_t session);
typedef void (*ne_session_get_status_fn)(ne_session_t session, dispatch_queue_t queue, void (^handler)(int status));
typedef void (*ne_session_set_event_handler_fn)(ne_session_t session, dispatch_queue_t queue, void (^handler)(int event, void *info));

static ne_session_create_fn p_ne_session_create = NULL;
static ne_session_start_fn p_ne_session_start = NULL;
static ne_session_stop_fn p_ne_session_stop = NULL;
static ne_session_release_fn p_ne_session_release = NULL;
static ne_session_get_status_fn p_ne_session_get_status = NULL;
static ne_session_set_event_handler_fn p_ne_session_set_event_handler = NULL;

static void LoadNetworkExtensionSymbols(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/Frameworks/NetworkExtension.framework/NetworkExtension", RTLD_NOW);
        void *handle = dlopen("/usr/lib/system/libsystem_networkextension.dylib", RTLD_NOW);
        if (!handle) {
            handle = RTLD_DEFAULT;
        }
        p_ne_session_create = (ne_session_create_fn)dlsym(handle, "ne_session_create");
        p_ne_session_start = (ne_session_start_fn)dlsym(handle, "ne_session_start");
        p_ne_session_stop = (ne_session_stop_fn)dlsym(handle, "ne_session_stop");
        p_ne_session_release = (ne_session_release_fn)dlsym(handle, "ne_session_release");
        p_ne_session_get_status = (ne_session_get_status_fn)dlsym(handle, "ne_session_get_status");
        p_ne_session_set_event_handler = (ne_session_set_event_handler_fn)dlsym(handle, "ne_session_set_event_handler");
    });
}

@interface NEConfigurationManager : NSObject
+ (instancetype)sharedManager;
+ (instancetype)sharedManagerForAllUsers;
- (void)loadConfigurationsWithCompletionQueue:(dispatch_queue_t)queue
                                      handler:(void (^)(NSArray *configurations, NSError *error))handler;
@end

@interface QXVPNManager ()
@property (nonatomic, assign) QXVPNStatus vpnStatus;
@property (nonatomic, assign) QXRunningMode runningMode;
@property (nonatomic, strong) NSUUID *qxConfigUUID;
@property (nonatomic, assign) ne_session_t session;
- (void)_handleModeStateNotification:(QXRunningMode)mode;
@end

static void QXDarwinStateCallback(CFNotificationCenterRef center,
                                  void *observer,
                                  CFNotificationName name,
                                  const void *object,
                                  CFDictionaryRef userInfo) {
    QXVPNManager *manager = (__bridge QXVPNManager *)observer;
    if (!manager || !name) return;

    QXRunningMode mode = QXRunningModeUnknown;
    if (CFEqual(name, kQXStateDirect)) {
        mode = QXRunningModeDirect;
    } else if (CFEqual(name, kQXStateGlobal)) {
        mode = QXRunningModeGlobal;
    } else if (CFEqual(name, kQXStateRule)) {
        mode = QXRunningModeRule;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        [manager _handleModeStateNotification:mode];
    });
}

@implementation QXVPNManager

+ (instancetype)sharedManager {
    static QXVPNManager *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[QXVPNManager alloc] init];
    });
    return instance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        LoadNetworkExtensionSymbols();
        _vpnStatus = QXVPNStatusDisconnected;
        _runningMode = QXRunningModeUnknown;
        [self _registerDarwinNotifications];
        [self _loadQXConfiguration];
    }
    return self;
}

- (void)dealloc {
    CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge const void *)self);
    if (_session && p_ne_session_release) {
        p_ne_session_release(_session);
        _session = NULL;
    }
}

- (BOOL)hasValidConfiguration {
    return self.qxConfigUUID != nil;
}

- (void)_registerDarwinNotifications {
    CFNotificationCenterRef center = CFNotificationCenterGetDarwinNotifyCenter();
    CFNotificationCenterAddObserver(center, (__bridge const void *)self, QXDarwinStateCallback, kQXStateDirect, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(center, (__bridge const void *)self, QXDarwinStateCallback, kQXStateGlobal, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    CFNotificationCenterAddObserver(center, (__bridge const void *)self, QXDarwinStateCallback, kQXStateRule, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
}

- (void)_handleModeStateNotification:(QXRunningMode)mode {
    if (mode != QXRunningModeUnknown) {
        self.runningMode = mode;
        [self _notifyStateChanged];
    }
}

- (void)_notifyStateChanged {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:QXVPNManagerStateDidChangeNotification object:self];
    });
}

- (void)_loadQXConfiguration {
    Class mgrClass = NSClassFromString(@"NEConfigurationManager");
    if (!mgrClass) {
        NSLog(@"[QXCC] NEConfigurationManager class not found");
        return;
    }

    NEConfigurationManager *manager = nil;
    if ([mgrClass respondsToSelector:@selector(sharedManager)]) {
        manager = [mgrClass sharedManager];
    } else if ([mgrClass respondsToSelector:@selector(sharedManagerForAllUsers)]) {
        manager = [mgrClass sharedManagerForAllUsers];
    }

    if (!manager || ![manager respondsToSelector:@selector(loadConfigurationsWithCompletionQueue:handler:)]) {
        NSLog(@"[QXCC] NEConfigurationManager unavailable");
        return;
    }

    __weak typeof(self) weakSelf = self;
    [manager loadConfigurationsWithCompletionQueue:dispatch_get_main_queue()
                                           handler:^(NSArray *configurations, NSError *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;

        if (error) {
            NSLog(@"[QXCC] Failed to load NEConfigurations: %@", error);
            return;
        }

        NSUUID *matchedUUID = nil;
        for (id config in configurations) {
            NSString *appID = nil;
            NSString *name = nil;
            NSUUID *identifier = nil;

            @try {
                appID = [config valueForKey:@"application"];
            } @catch (NSException *e) {}
            @try {
                name = [config valueForKey:@"name"];
            } @catch (NSException *e) {}
            @try {
                identifier = [config valueForKey:@"identifier"];
            } @catch (NSException *e) {}

            if (![identifier isKindOfClass:[NSUUID class]]) {
                continue;
            }

            if ([appID isKindOfClass:[NSString class]] && [appID isEqualToString:kQXBundleIdentifier]) {
                matchedUUID = identifier;
                break;
            }

            if (!matchedUUID && [name isKindOfClass:[NSString class]] &&
                [name rangeOfString:@"Quantumult" options:NSCaseInsensitiveSearch].location != NSNotFound) {
                matchedUUID = identifier;
            }
        }

        if (matchedUUID) {
            BOOL changed = ![matchedUUID isEqual:strongSelf.qxConfigUUID];
            strongSelf.qxConfigUUID = matchedUUID;
            if (changed || strongSelf.session == NULL) {
                [strongSelf _setupSessionWithUUID:matchedUUID];
            } else {
                [strongSelf _querySessionStatus];
            }
        } else {
            NSLog(@"[QXCC] Quantumult X VPN configuration not found");
        }
    }];
}

- (void)_setupSessionWithUUID:(NSUUID *)uuid {
    if (!uuid || !p_ne_session_create) return;

    if (self.session && p_ne_session_release) {
        p_ne_session_release(self.session);
        self.session = NULL;
    }

    uuid_t uuidBytes;
    [uuid getUUIDBytes:uuidBytes];

    // NESessionTypeVPN = 1
    self.session = p_ne_session_create(uuidBytes, 1);
    if (!self.session) {
        NSLog(@"[QXCC] ne_session_create returned NULL");
        return;
    }

    __weak typeof(self) weakSelf = self;
    if (p_ne_session_set_event_handler) {
        p_ne_session_set_event_handler(self.session, dispatch_get_main_queue(), ^(int event, void *info) {
            __strong typeof(weakSelf) strongSelf = weakSelf;
            [strongSelf _querySessionStatus];
        });
    }

    [self _querySessionStatus];
}

- (void)_querySessionStatus {
    if (!self.session || !p_ne_session_get_status) return;

    __weak typeof(self) weakSelf = self;
    p_ne_session_get_status(self.session, dispatch_get_main_queue(), ^(int status) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;

        strongSelf.vpnStatus = (QXVPNStatus)status;
        if (strongSelf.vpnStatus == QXVPNStatusConnected) {
            [strongSelf _postDarwinNotification:kQXCmdQuery];
        }
        [strongSelf _notifyStateChanged];
    });
}

- (void)_postDarwinNotification:(CFStringRef)name {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), name, NULL, NULL, true);
}

#pragma mark - Public API

- (void)refreshState {
    if (!self.qxConfigUUID || !self.session) {
        [self _loadQXConfiguration];
    } else {
        [self _querySessionStatus];
    }
    [self _postDarwinNotification:kQXCmdQuery];
}

- (void)toggleVPN {
    if (!self.session) {
        [self _loadQXConfiguration];
        return;
    }

    if (self.vpnStatus == QXVPNStatusConnected ||
        self.vpnStatus == QXVPNStatusConnecting ||
        self.vpnStatus == QXVPNStatusReasserting) {
        if (p_ne_session_stop) {
            p_ne_session_stop(self.session);
        }
    } else {
        if (p_ne_session_start) {
            p_ne_session_start(self.session);
        }
    }
}

- (void)switchToMode:(QXRunningMode)mode {
    // Optimistically update UI highlight; TunnelHook will confirm via state notification
    self.runningMode = mode;
    [self _notifyStateChanged];

    // Ensure VPN is started if currently disconnected
    if (self.vpnStatus != QXVPNStatusConnected &&
        self.vpnStatus != QXVPNStatusConnecting &&
        self.session && p_ne_session_start) {
        p_ne_session_start(self.session);
    }

    CFStringRef cmd = NULL;
    switch (mode) {
        case QXRunningModeDirect:
            cmd = kQXCmdDirect;
            break;
        case QXRunningModeGlobal:
            cmd = kQXCmdGlobal;
            break;
        case QXRunningModeRule:
            cmd = kQXCmdRule;
            break;
        default:
            return;
    }

    [self _postDarwinNotification:cmd];

    // If VPN was just started, re-send once after tunnel initializes
    if (self.vpnStatus != QXVPNStatusConnected) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self _postDarwinNotification:cmd];
        });
    }
}

@end
