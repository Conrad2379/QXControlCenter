#import <Foundation/Foundation.h>
#import <NetworkExtension/NetworkExtension.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdlib.h>
#include <string.h>

static NSString *const kQXBundlePrefix    = @"com.crossutility.quantumult-x";
static NSString *const kQXAppGroupSuite   = @"group.com.crossutility.quantumult-x";
static NSString *const kQXOutboundModeKey = @"kQTXOutboundMode";

// Darwin notification names shared with QXCCModule
static CFStringRef const kQXCmdDirect = CFSTR("com.conrad2379.qxcc.cmd.direct");
static CFStringRef const kQXCmdGlobal = CFSTR("com.conrad2379.qxcc.cmd.proxy");
static CFStringRef const kQXCmdRule   = CFSTR("com.conrad2379.qxcc.cmd.filter");
static CFStringRef const kQXCmdQuery  = CFSTR("com.conrad2379.qxcc.cmd.query");

static CFStringRef const kQXStateDirect = CFSTR("com.conrad2379.qxcc.state.direct");
static CFStringRef const kQXStateGlobal = CFSTR("com.conrad2379.qxcc.state.proxy");
static CFStringRef const kQXStateRule   = CFSTR("com.conrad2379.qxcc.state.filter");

static NSString *const kDefaultsKeyLast         = @"qxcc_last_mode";
static NSString *const kDefaultsKeyStartOptions = @"qxcc_saved_start_options";

static __weak NEPacketTunnelProvider *gActiveTunnelProvider = nil;
static NSMutableArray<Class> *gModeManagerClasses = nil;
static BOOL gOutboundModeIsObject = NO;

typedef void (*StartTunnelIMP)(id, SEL, NSDictionary *, void (^)(NSError *));
static StartTunnelIMP gOrigStartTunnel = NULL;

static void QXPostStateNotification(NSString *modeKey) {
    CFStringRef notif = NULL;
    if ([modeKey isEqualToString:@"direct"]) {
        notif = kQXStateDirect;
    } else if ([modeKey isEqualToString:@"proxy"]) {
        notif = kQXStateGlobal;
    } else if ([modeKey isEqualToString:@"filter"]) {
        notif = kQXStateRule;
    }
    if (notif) {
        [[NSUserDefaults standardUserDefaults] setObject:modeKey forKey:kDefaultsKeyLast];
        [[NSUserDefaults standardUserDefaults] synchronize];
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), notif, NULL, NULL, true);
    }
}

// Quantumult X 1.8.1 kQTXOutboundMode enum: 0 = direct (直连), 1 = proxy (全局), 2 = filter (规则)
static NSString *QXModeKeyFromIntegerValue(NSInteger val) {
    switch (val) {
        case 0: return @"direct";
        case 1: return @"proxy";
        case 2: return @"filter";
        default: return nil;
    }
}

static NSInteger QXIntegerFromModeKey(NSString *modeKey) {
    if ([modeKey isEqualToString:@"direct"]) return 0;
    if ([modeKey isEqualToString:@"proxy"])  return 1;
    if ([modeKey isEqualToString:@"filter"]) return 2;
    return 2;
}

static id QXResolveInstanceForClass(Class targetCls) {
    if (!targetCls) return nil;

    NSArray<NSString *> *singletons = @[@"sharedManager", @"sharedInstance", @"defaultManager", @"shared", @"manager"];
    for (NSString *selStr in singletons) {
        SEL sel = NSSelectorFromString(selStr);
        if ([targetCls respondsToSelector:sel]) {
            id obj = ((id (*)(id, SEL))objc_msgSend)(targetCls, sel);
            if (obj) return obj;
        }
    }

    NEPacketTunnelProvider *provider = gActiveTunnelProvider;
    if (provider) {
        Class cls = [provider class];
        while (cls && cls != [NSObject class]) {
            unsigned int count = 0;
            Ivar *ivars = class_copyIvarList(cls, &count);
            for (unsigned int i = 0; i < count; i++) {
                const char *type = ivar_getTypeEncoding(ivars[i]);
                if (type && type[0] == '@') {
                    id val = object_getIvar(provider, ivars[i]);
                    if (val && [val isKindOfClass:targetCls]) {
                        free(ivars);
                        return val;
                    }
                }
            }
            free(ivars);
            cls = class_getSuperclass(cls);
        }
    }

    return nil;
}

static NSArray *QXResolveAllModeManagers(void) {
    NSMutableArray *managers = [NSMutableArray array];
    for (Class cls in gModeManagerClasses) {
        id inst = QXResolveInstanceForClass(cls);
        if (inst && ![managers containsObject:inst]) {
            [managers addObject:inst];
        }
    }
    return managers;
}

static void QXQueryAndBroadcastCurrentMode(void) {
    NSUserDefaults *qxSuite = [[NSUserDefaults alloc] initWithSuiteName:kQXAppGroupSuite];
    id rawVal = [qxSuite objectForKey:kQXOutboundModeKey];
    if ([rawVal isKindOfClass:[NSNumber class]]) {
        NSString *key = QXModeKeyFromIntegerValue([rawVal integerValue]);
        if (key) {
            QXPostStateNotification(key);
            return;
        }
    }

    NSArray *managers = QXResolveAllModeManagers();
    for (id m in managers) {
        if ([m respondsToSelector:@selector(outboundMode)] && !gOutboundModeIsObject) {
            NSInteger val = ((NSInteger (*)(id, SEL))objc_msgSend)(m, @selector(outboundMode));
            NSString *key = QXModeKeyFromIntegerValue(val);
            if (key) {
                QXPostStateNotification(key);
                return;
            }
        }
    }
}

static void QXSwitchOutboundMode(NSString *modeKey) {
    NSInteger modeInt = QXIntegerFromModeKey(modeKey);

    // 1. Persist kQTXOutboundMode in Quantumult X's App Group so the main App UI icon stays in sync
    NSUserDefaults *qxSuite = [[NSUserDefaults alloc] initWithSuiteName:kQXAppGroupSuite];
    [qxSuite setInteger:modeInt forKey:kQXOutboundModeKey];
    [qxSuite synchronize];

    // 2. Live-switch active routing & rewrite engines inside the Tunnel extension
    NSArray *managers = QXResolveAllModeManagers();
    SEL updateAPISel = @selector(updateOutboundMode:throughAPI:withCompletionHandler:);
    SEL updateSel    = @selector(updateOutboundMode:withCompletionHandler:);
    SEL setSel       = @selector(setOutboundMode:);

    dispatch_async(dispatch_get_main_queue(), ^{
        for (id mgr in managers) {
            void (^completion)(id) = ^(id result) {
                QXPostStateNotification(modeKey);
            };

            if ([mgr respondsToSelector:updateAPISel]) {
                ((void (*)(id, SEL, NSInteger, BOOL, id))objc_msgSend)(mgr, updateAPISel, modeInt, YES, completion);
            } else if ([mgr respondsToSelector:updateSel]) {
                ((void (*)(id, SEL, NSInteger, id))objc_msgSend)(mgr, updateSel, modeInt, completion);
            } else if ([mgr respondsToSelector:setSel]) {
                ((void (*)(id, SEL, NSInteger))objc_msgSend)(mgr, setSel, modeInt);
            }
        }
        QXPostStateNotification(modeKey);
    });
}

static void QXDarwinCmdCallback(CFNotificationCenterRef center,
                                void *observer,
                                CFNotificationName name,
                                const void *object,
                                CFDictionaryRef userInfo) {
    if (!name) return;

    if (CFEqual(name, kQXCmdDirect)) {
        QXSwitchOutboundMode(@"direct");
    } else if (CFEqual(name, kQXCmdGlobal)) {
        QXSwitchOutboundMode(@"proxy");
    } else if (CFEqual(name, kQXCmdRule)) {
        QXSwitchOutboundMode(@"filter");
    } else if (CFEqual(name, kQXCmdQuery)) {
        QXQueryAndBroadcastCurrentMode();
    }
}

static NSDictionary *QXDefaultStartOptions(void) {
    return @{
        @"AuthMethod": @"Password",
        @"ServerAddress": @"127.0.0.1",
        @"kQTXTunnelProviderStartedFromContainerApp": @1
    };
}

static void SwizzledStartTunnel(id self, SEL _cmd, NSDictionary *options, void (^completionHandler)(NSError *)) {
    gActiveTunnelProvider = (NEPacketTunnelProvider *)self;

    NSDictionary *effectiveOptions = options;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

    if (options && options.count > 0) {
        @try {
            NSData *plistData = [NSPropertyListSerialization dataWithPropertyList:options
                                                                           format:NSPropertyListBinaryFormat_v1_0
                                                                          options:0
                                                                            error:nil];
            if (plistData) {
                [defaults setObject:plistData forKey:kDefaultsKeyStartOptions];
                [defaults synchronize];
            }
        } @catch (NSException *e) {}
    } else {
        NSDictionary *savedOptions = nil;
        NSData *savedData = [defaults dataForKey:kDefaultsKeyStartOptions];
        if (savedData) {
            @try {
                id obj = [NSPropertyListSerialization propertyListWithData:savedData
                                                                   options:NSPropertyListImmutable
                                                                    format:NULL
                                                                     error:nil];
                if ([obj isKindOfClass:[NSDictionary class]] && [obj count] > 0) {
                    savedOptions = (NSDictionary *)obj;
                }
            } @catch (NSException *e) {}
        }
        effectiveOptions = savedOptions ?: QXDefaultStartOptions();
    }

    void (^wrappedCompletion)(NSError *) = ^(NSError *error) {
        if (!error) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                QXQueryAndBroadcastCurrentMode();
            });
        }
        if (completionHandler) {
            completionHandler(error);
        }
    };

    if (gOrigStartTunnel) {
        gOrigStartTunnel(self, _cmd, effectiveOptions, wrappedCompletion);
    }
}

static void QXInstallTunnelHooks(void) {
    gModeManagerClasses = [NSMutableArray array];

    int numClasses = objc_getClassList(NULL, 0);
    if (numClasses <= 0) return;

    Class *classes = (Class *)malloc(sizeof(Class) * (size_t)numClasses);
    if (!classes) return;

    numClasses = objc_getClassList(classes, numClasses);
    Class tunnelCls = objc_getClass("QTXPacketTunnelProvider");

    for (int i = 0; i < numClasses; i++) {
        Class cls = classes[i];
        const char *cName = class_getName(cls);
        if (!cName || strncmp(cName, "QTX", 3) != 0) {
            continue;
        }

        unsigned int mCount = 0;
        Method *ownMethods = class_copyMethodList(cls, &mCount);
        Method updateMethod = NULL;
        for (unsigned int j = 0; j < mCount; j++) {
            SEL sel = method_getName(ownMethods[j]);
            if (sel == @selector(updateOutboundMode:throughAPI:withCompletionHandler:) ||
                sel == @selector(updateOutboundMode:withCompletionHandler:)) {
                updateMethod = ownMethods[j];
                break;
            }
        }
        free(ownMethods);

        if (updateMethod) {
            [gModeManagerClasses addObject:cls];
            char *argType = method_copyArgumentType(updateMethod, 2);
            if (argType) {
                gOutboundModeIsObject = (argType[0] == '@');
                free(argType);
            }
        }
    }
    free(classes);

    if (tunnelCls) {
        Method startMethod = class_getInstanceMethod(tunnelCls, @selector(startTunnelWithOptions:completionHandler:));
        if (startMethod && !gOrigStartTunnel) {
            gOrigStartTunnel = (StartTunnelIMP)method_setImplementation(startMethod, (IMP)SwizzledStartTunnel);
        }
    }
}

%ctor {
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if (!bundleID || ![bundleID hasPrefix:kQXBundlePrefix]) {
        return;
    }

    if (![bundleID isEqualToString:kQXBundlePrefix] && objc_getClass("NEPacketTunnelProvider")) {
        QXInstallTunnelHooks();

        CFNotificationCenterRef center = CFNotificationCenterGetDarwinNotifyCenter();
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdDirect, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdGlobal, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdRule, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdQuery, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    }
}
