#import "QXVPNManager.h"
#import <roothide.h>
#import <spawn.h>
#import <sys/wait.h>
#import <unistd.h>

extern char **environ;

NSString *const QXVPNManagerStateDidChangeNotification = @"QXVPNManagerStateDidChangeNotification";

// Darwin notification names shared with QXTunnelHook
static CFStringRef const kQXCmdDirect = CFSTR("com.conrad2379.qxcc.cmd.direct");
static CFStringRef const kQXCmdGlobal = CFSTR("com.conrad2379.qxcc.cmd.proxy");
static CFStringRef const kQXCmdRule   = CFSTR("com.conrad2379.qxcc.cmd.filter");
static CFStringRef const kQXCmdQuery  = CFSTR("com.conrad2379.qxcc.cmd.query");

static CFStringRef const kQXStateDirect = CFSTR("com.conrad2379.qxcc.state.direct");
static CFStringRef const kQXStateGlobal = CFSTR("com.conrad2379.qxcc.state.proxy");
static CFStringRef const kQXStateRule   = CFSTR("com.conrad2379.qxcc.state.filter");

@interface QXVPNManager ()
@property (nonatomic, assign) QXVPNStatus vpnStatus;
@property (nonatomic, assign) QXRunningMode runningMode;
@property (nonatomic, assign) BOOL hasValidConfiguration;
@property (nonatomic, strong) dispatch_queue_t helperQueue;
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
        _vpnStatus = QXVPNStatusDisconnected;
        _runningMode = QXRunningModeUnknown;
        _hasValidConfiguration = NO;
        _helperQueue = dispatch_queue_create("com.conrad2379.qxcc.helper", DISPATCH_QUEUE_SERIAL);
        [self _registerDarwinNotifications];
        [self refreshState];
    }
    return self;
}

- (void)dealloc {
    CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), (__bridge const void *)self);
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

- (void)_postDarwinNotification:(CFStringRef)name {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), name, NULL, NULL, true);
}

- (NSString *)_runHelperCommandSync:(NSString *)arg {
    const char *helperPath = jbroot("/usr/bin/qxctl");
    if (!helperPath || access(helperPath, X_OK) != 0) {
        NSLog(@"[QXCC] qxctl helper not found at %s", helperPath ?: "(null)");
        return @"error:missing_helper";
    }

    int pipefd[2];
    if (pipe(pipefd) != 0) {
        return @"error:pipe";
    }

    posix_spawn_file_actions_t actions;
    posix_spawn_file_actions_init(&actions);
    posix_spawn_file_actions_addclose(&actions, pipefd[0]);
    posix_spawn_file_actions_adddup2(&actions, pipefd[1], STDOUT_FILENO);
    posix_spawn_file_actions_addclose(&actions, pipefd[1]);

    char *argv[] = { (char *)helperPath, (char *)arg.UTF8String, NULL };
    pid_t pid = 0;
    int spawnResult = posix_spawn(&pid, helperPath, &actions, NULL, argv, environ);
    posix_spawn_file_actions_destroy(&actions);
    close(pipefd[1]);

    if (spawnResult != 0) {
        close(pipefd[0]);
        NSLog(@"[QXCC] posix_spawn qxctl failed: %d", spawnResult);
        return @"error:spawn";
    }

    NSMutableData *outData = [NSMutableData data];
    char buf[256];
    ssize_t n = 0;
    while ((n = read(pipefd[0], buf, sizeof(buf))) > 0) {
        [outData appendBytes:buf length:(NSUInteger)n];
    }
    close(pipefd[0]);

    int status = 0;
    waitpid(pid, &status, 0);

    NSString *output = [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding];
    output = [output stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSLog(@"[QXCC] qxctl %@ -> %@", arg, output);
    return output ?: @"";
}

- (void)_applyHelperOutput:(NSString *)output {
    if ([output isEqualToString:@"connected"]) {
        self.hasValidConfiguration = YES;
        self.vpnStatus = QXVPNStatusConnected;
        [self _postDarwinNotification:kQXCmdQuery];
    } else if ([output isEqualToString:@"connecting"]) {
        self.hasValidConfiguration = YES;
        self.vpnStatus = QXVPNStatusConnecting;
    } else if ([output isEqualToString:@"disconnecting"]) {
        self.hasValidConfiguration = YES;
        self.vpnStatus = QXVPNStatusDisconnecting;
    } else if ([output isEqualToString:@"disconnected"]) {
        self.hasValidConfiguration = YES;
        self.vpnStatus = QXVPNStatusDisconnected;
    } else if ([output isEqualToString:@"not_found"]) {
        self.hasValidConfiguration = NO;
        self.vpnStatus = QXVPNStatusDisconnected;
    }
    [self _notifyStateChanged];
}

- (void)_runHelperAsync:(NSString *)cmd followUpRefresh:(BOOL)followUp {
    __weak typeof(self) weakSelf = self;
    dispatch_async(self.helperQueue, ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;

        NSString *result = [strongSelf _runHelperCommandSync:cmd];
        dispatch_async(dispatch_get_main_queue(), ^{
            [strongSelf _applyHelperOutput:result];
        });

        if (followUp) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.9 * NSEC_PER_SEC)), strongSelf.helperQueue, ^{
                NSString *st = [strongSelf _runHelperCommandSync:@"status"];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [strongSelf _applyHelperOutput:st];
                });
            });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.2 * NSEC_PER_SEC)), strongSelf.helperQueue, ^{
                NSString *st = [strongSelf _runHelperCommandSync:@"status"];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [strongSelf _applyHelperOutput:st];
                });
            });
        }
    });
}

#pragma mark - Public API

- (void)refreshState {
    [self _runHelperAsync:@"status" followUpRefresh:NO];
    [self _postDarwinNotification:kQXCmdQuery];
}

- (void)toggleVPN {
    [self _runHelperAsync:@"toggle" followUpRefresh:YES];
}

- (void)switchToMode:(QXRunningMode)mode {
    self.runningMode = mode;
    [self _notifyStateChanged];

    BOOL needsStart = (self.vpnStatus != QXVPNStatusConnected && self.vpnStatus != QXVPNStatusConnecting);
    if (needsStart) {
        [self _runHelperAsync:@"start" followUpRefresh:YES];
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

    if (needsStart) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [self _postDarwinNotification:cmd];
        });
    }
}

@end
