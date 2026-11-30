#import <Foundation/Foundation.h>
#import <NetworkExtension/NetworkExtension.h>
#import <objc/message.h>
#import <objc/runtime.h>
#include <stdlib.h>

static NSString *const kQXBundlePrefix = @"com.crossutility.quantumult-x";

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
static __weak id gModeManager = nil;
static Class gModeManagerClass = Nil;
static BOOL gOutboundModeIsObject = NO;

typedef void (*StartTunnelIMP)(id, SEL, NSDictionary *, void (^)(NSError *));
static StartTunnelIMP gOrigStartTunnel = NULL;

typedef void (*UpdateModeObjIMP)(id, SEL, id, id);
typedef void (*UpdateModeIntIMP)(id, SEL, NSInteger, id);
static IMP gOrigUpdateMode = NULL;

static NSString *QXLogFilePath(void) {
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    NSString *dir = caches.firstObject ?: NSTemporaryDirectory();
    return [dir stringByAppendingPathComponent:@"qxcc_mode.log"];
}

static void QXAppendLog(NSString *line) {
    NSLog(@"[QXCC] %@", line);
    @try {
        NSString *logPath = QXLogFilePath();
        NSString *entry = [NSString stringWithFormat:@"[%@] %@\n", [NSDate date], line];
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:logPath]) {
            [entry writeToFile:logPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        } else {
            NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:logPath];
            [fh seekToEndOfFile];
            [fh writeData:[entry dataUsingEncoding:NSUTF8StringEncoding]];
            [fh closeFile];
        }
    } @catch (NSException *e) {}
}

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

static NSString *QXModeKeyFromObjectValue(id val) {
    if (![val isKindOfClass:[NSString class]]) return nil;
    NSString *lower = [(NSString *)val lowercaseString];
    if ([lower containsString:@"direct"]) return @"direct";
    if ([lower containsString:@"proxy"])  return @"proxy";
    if ([lower containsString:@"filter"] || [lower containsString:@"rule"]) return @"filter";
    return nil;
}

static NSString *QXModeKeyFromIntegerValue(NSInteger val) {
    switch (val) {
        case 0: return @"filter";
        case 1: return @"proxy";
        case 2: return @"direct";
        default: return nil;
    }
}

static NSInteger QXIntegerFromModeKey(NSString *modeKey) {
    if ([modeKey isEqualToString:@"filter"]) return 0;
    if ([modeKey isEqualToString:@"proxy"])  return 1;
    if ([modeKey isEqualToString:@"direct"]) return 2;
    return 0;
}

static NSString *QXObjectStringFromModeKey(NSString *modeKey) {
    if ([modeKey isEqualToString:@"direct"]) return @"all_direct";
    if ([modeKey isEqualToString:@"proxy"])  return @"all_proxy";
    return @"filter";
}

static id QXResolveModeManager(void) {
    if (gModeManager) return gModeManager;

    // 1. Try common singleton selectors on gModeManagerClass
    if (gModeManagerClass) {
        NSArray<NSString *> *singletons = @[@"sharedManager", @"sharedInstance", @"defaultManager", @"shared", @"manager"];
        for (NSString *selStr in singletons) {
            SEL sel = NSSelectorFromString(selStr);
            if ([gModeManagerClass respondsToSelector:sel]) {
                id obj = ((id (*)(id, SEL))objc_msgSend)(gModeManagerClass, sel);
                if (obj) {
                    gModeManager = obj;
                    QXAppendLog([NSString stringWithFormat:@"Resolved mode manager via +[%@ %@]", NSStringFromClass(gModeManagerClass), selStr]);
                    return gModeManager;
                }
            }
        }
    }

    // 2. Scan ivars of gActiveTunnelProvider for an instance of gModeManagerClass
    NEPacketTunnelProvider *provider = gActiveTunnelProvider;
    if (provider && gModeManagerClass) {
        Class cls = [provider class];
        while (cls && cls != [NSObject class]) {
            unsigned int count = 0;
            Ivar *ivars = class_copyIvarList(cls, &count);
            for (unsigned int i = 0; i < count; i++) {
                const char *type = ivar_getTypeEncoding(ivars[i]);
                if (type && type[0] == '@') {
                    id val = object_getIvar(provider, ivars[i]);
                    if (val && [val isKindOfClass:gModeManagerClass]) {
                        gModeManager = val;
                        QXAppendLog([NSString stringWithFormat:@"Resolved mode manager via provider ivar %s (%@)",
                                     ivar_getName(ivars[i]), NSStringFromClass([val class])]);
                        free(ivars);
                        return gModeManager;
                    }
                }
            }
            free(ivars);
            cls = class_getSuperclass(cls);
        }
    }

    return nil;
}

static void QXQueryAndBroadcastCurrentMode(void) {
    id mgr = QXResolveModeManager();
    if (!mgr) {
        NSString *lastMode = [[NSUserDefaults standardUserDefaults] stringForKey:kDefaultsKeyLast];
        if (lastMode) QXPostStateNotification(lastMode);
        return;
    }

    SEL getSel = @selector(outboundMode);
    if (![mgr respondsToSelector:getSel]) return;

    if (gOutboundModeIsObject) {
        id val = ((id (*)(id, SEL))objc_msgSend)(mgr, getSel);
        QXAppendLog([NSString stringWithFormat:@"Current outboundMode (obj) = %@", val]);
        NSString *key = QXModeKeyFromObjectValue(val);
        if (key) QXPostStateNotification(key);
    } else {
        NSInteger val = ((NSInteger (*)(id, SEL))objc_msgSend)(mgr, getSel);
        QXAppendLog([NSString stringWithFormat:@"Current outboundMode (int) = %ld", (long)val]);
        NSString *key = QXModeKeyFromIntegerValue(val);
        if (key) QXPostStateNotification(key);
    }
}

static void QXSwitchOutboundMode(NSString *modeKey) {
    id mgr = QXResolveModeManager();
    if (!mgr) {
        QXAppendLog([NSString stringWithFormat:@"Cannot switch to %@: mode manager instance not found (class=%@)",
                     modeKey, NSStringFromClass(gModeManagerClass)]);
        return;
    }

    SEL updateSel = @selector(updateOutboundMode:withCompletionHandler:);
    SEL setSel = @selector(setOutboundMode:);

    dispatch_async(dispatch_get_main_queue(), ^{
        if ([mgr respondsToSelector:updateSel]) {
            void (^completion)(id) = ^(id result) {
                QXAppendLog([NSString stringWithFormat:@"updateOutboundMode(%@) completed", modeKey]);
                QXPostStateNotification(modeKey);
            };

            if (gOutboundModeIsObject) {
                NSString *modeStr = QXObjectStringFromModeKey(modeKey);
                QXAppendLog([NSString stringWithFormat:@"Calling [%@ updateOutboundMode:@\"%@\" withCompletionHandler:]",
                             NSStringFromClass([mgr class]), modeStr]);
                ((void (*)(id, SEL, id, id))objc_msgSend)(mgr, updateSel, modeStr, completion);
            } else {
                NSInteger modeInt = QXIntegerFromModeKey(modeKey);
                QXAppendLog([NSString stringWithFormat:@"Calling [%@ updateOutboundMode:%ld withCompletionHandler:]",
                             NSStringFromClass([mgr class]), (long)modeInt]);
                ((void (*)(id, SEL, NSInteger, id))objc_msgSend)(mgr, updateSel, modeInt, completion);
            }
            QXPostStateNotification(modeKey);
        } else if ([mgr respondsToSelector:setSel]) {
            if (gOutboundModeIsObject) {
                NSString *modeStr = QXObjectStringFromModeKey(modeKey);
                ((void (*)(id, SEL, id))objc_msgSend)(mgr, setSel, modeStr);
            } else {
                NSInteger modeInt = QXIntegerFromModeKey(modeKey);
                ((void (*)(id, SEL, NSInteger))objc_msgSend)(mgr, setSel, modeInt);
            }
            QXPostStateNotification(modeKey);
        }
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

static void SwizzledUpdateModeObj(id self, SEL _cmd, id mode, id completion) {
    gModeManager = self;
    QXAppendLog([NSString stringWithFormat:@"Observed updateOutboundMode(obj)=%@ on %@", mode, NSStringFromClass([self class])]);
    NSString *key = QXModeKeyFromObjectValue(mode);
    if (key) QXPostStateNotification(key);
    if (gOrigUpdateMode) {
        ((UpdateModeObjIMP)gOrigUpdateMode)(self, _cmd, mode, completion);
    }
}

static void SwizzledUpdateModeInt(id self, SEL _cmd, NSInteger mode, id completion) {
    gModeManager = self;
    QXAppendLog([NSString stringWithFormat:@"Observed updateOutboundMode(int)=%ld on %@", (long)mode, NSStringFromClass([self class])]);
    NSString *key = QXModeKeyFromIntegerValue(mode);
    if (key) QXPostStateNotification(key);
    if (gOrigUpdateMode) {
        ((UpdateModeIntIMP)gOrigUpdateMode)(self, _cmd, mode, completion);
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
        QXAppendLog([NSString stringWithFormat:@"startTunnel completion error=%@", error ?: @"nil (SUCCESS)"]);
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
    int numClasses = objc_getClassList(NULL, 0);
    if (numClasses <= 0) return;

    Class *classes = (Class *)malloc(sizeof(Class) * (size_t)numClasses);
    if (!classes) return;

    numClasses = objc_getClassList(classes, numClasses);
    Class tunnelCls = objc_getClass("QTXPacketTunnelProvider");

    for (int i = 0; i < numClasses; i++) {
        Class cls = classes[i];
        Method updateMethod = class_getInstanceMethod(cls, @selector(updateOutboundMode:withCompletionHandler:));
        if (updateMethod) {
            // Make sure this class actually implements it (not just inherited from NSObject)
            unsigned int mCount = 0;
            Method *ownMethods = class_copyMethodList(cls, &mCount);
            BOOL ownsMethod = NO;
            for (unsigned int j = 0; j < mCount; j++) {
                if (method_getName(ownMethods[j]) == @selector(updateOutboundMode:withCompletionHandler:)) {
                    ownsMethod = YES;
                    break;
                }
            }
            free(ownMethods);

            if (ownsMethod) {
                gModeManagerClass = cls;
                char *argType = method_copyArgumentType(updateMethod, 2);
                if (argType) {
                    gOutboundModeIsObject = (argType[0] == '@');
                    QXAppendLog([NSString stringWithFormat:@"Found mode manager class %@, updateOutboundMode arg2=%s (isObj=%d)",
                                 NSStringFromClass(cls), argType, gOutboundModeIsObject]);
                    free(argType);
                }
                if (!gOrigUpdateMode) {
                    IMP replacement = gOutboundModeIsObject ? (IMP)SwizzledUpdateModeObj : (IMP)SwizzledUpdateModeInt;
                    gOrigUpdateMode = method_setImplementation(updateMethod, replacement);
                }
                break;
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

    QXAppendLog([NSString stringWithFormat:@"QXTunnelHook v1.0.8 ready (tunnel=%@, modeMgr=%@)",
                 NSStringFromClass(tunnelCls), NSStringFromClass(gModeManagerClass)]);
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
