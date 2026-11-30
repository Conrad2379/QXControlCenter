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
static BOOL gOutboundModeIsObject = NO;

typedef void (*StartTunnelIMP)(id, SEL, NSDictionary *, void (^)(NSError *));
static StartTunnelIMP gOrigStartTunnel = NULL;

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
    // Standard Quantumult X enum mapping: 0 = filter/rule, 1 = all_proxy, 2 = all_direct (logged for verification)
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

static void QXQueryAndBroadcastCurrentMode(void) {
    NEPacketTunnelProvider *provider = gActiveTunnelProvider;
    if (!provider) {
        NSString *lastMode = [[NSUserDefaults standardUserDefaults] stringForKey:kDefaultsKeyLast];
        if (lastMode) QXPostStateNotification(lastMode);
        return;
    }

    SEL getSel = @selector(outboundMode);
    if (![provider respondsToSelector:getSel]) return;

    if (gOutboundModeIsObject) {
        id val = ((id (*)(id, SEL))objc_msgSend)(provider, getSel);
        QXAppendLog([NSString stringWithFormat:@"Current outboundMode (obj) = %@", val]);
        NSString *key = QXModeKeyFromObjectValue(val);
        if (key) QXPostStateNotification(key);
    } else {
        NSInteger val = ((NSInteger (*)(id, SEL))objc_msgSend)(provider, getSel);
        QXAppendLog([NSString stringWithFormat:@"Current outboundMode (int) = %ld", (long)val]);
        NSString *key = QXModeKeyFromIntegerValue(val);
        if (key) QXPostStateNotification(key);
    }
}

static void QXSwitchOutboundMode(NSString *modeKey) {
    NEPacketTunnelProvider *provider = gActiveTunnelProvider;
    if (!provider) {
        QXAppendLog([NSString stringWithFormat:@"Cannot switch to %@: no active provider", modeKey]);
        return;
    }

    SEL updateSel = @selector(updateOutboundMode:withCompletionHandler:);
    SEL setSel = @selector(setOutboundMode:);

    dispatch_async(dispatch_get_main_queue(), ^{
        if ([provider respondsToSelector:updateSel]) {
            void (^completion)(id) = ^(id result) {
                QXAppendLog([NSString stringWithFormat:@"updateOutboundMode(%@) completed", modeKey]);
                QXPostStateNotification(modeKey);
            };

            if (gOutboundModeIsObject) {
                NSString *modeStr = QXObjectStringFromModeKey(modeKey);
                QXAppendLog([NSString stringWithFormat:@"Calling updateOutboundMode:@\"%@\" withCompletionHandler:", modeStr]);
                ((void (*)(id, SEL, id, id))objc_msgSend)(provider, updateSel, modeStr, completion);
            } else {
                NSInteger modeInt = QXIntegerFromModeKey(modeKey);
                QXAppendLog([NSString stringWithFormat:@"Calling updateOutboundMode:%ld withCompletionHandler:", (long)modeInt]);
                ((void (*)(id, SEL, NSInteger, id))objc_msgSend)(provider, updateSel, modeInt, completion);
            }
            QXPostStateNotification(modeKey);
        } else if ([provider respondsToSelector:setSel]) {
            if (gOutboundModeIsObject) {
                NSString *modeStr = QXObjectStringFromModeKey(modeKey);
                ((void (*)(id, SEL, id))objc_msgSend)(provider, setSel, modeStr);
            } else {
                NSInteger modeInt = QXIntegerFromModeKey(modeKey);
                ((void (*)(id, SEL, NSInteger))objc_msgSend)(provider, setSel, modeInt);
            }
            QXPostStateNotification(modeKey);
        } else {
            QXAppendLog(@"Provider does not respond to updateOutboundMode:withCompletionHandler: or setOutboundMode:");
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
    Class cls = objc_getClass("QTXPacketTunnelProvider");
    if (!cls) {
        // Fallback: find any non-NE subclass of NEPacketTunnelProvider
        Class baseClass = objc_getClass("NEPacketTunnelProvider");
        if (!baseClass) return;
        int numClasses = objc_getClassList(NULL, 0);
        if (numClasses <= 0) return;
        Class *classes = (Class *)malloc(sizeof(Class) * (size_t)numClasses);
        if (!classes) return;
        numClasses = objc_getClassList(classes, numClasses);
        for (int i = 0; i < numClasses; i++) {
            NSString *name = NSStringFromClass(classes[i]);
            if ([name hasPrefix:@"NE"]) continue;
            Class superCls = class_getSuperclass(classes[i]);
            while (superCls) {
                if (superCls == baseClass) {
                    cls = classes[i];
                    break;
                }
                superCls = class_getSuperclass(superCls);
            }
            if (cls) break;
        }
        free(classes);
    }

    if (!cls) return;

    // Inspect exact runtime type encoding of outboundMode & updateOutboundMode:withCompletionHandler:
    Method getModeMethod = class_getInstanceMethod(cls, @selector(outboundMode));
    if (getModeMethod) {
        char *retType = method_copyReturnType(getModeMethod);
        if (retType) {
            gOutboundModeIsObject = (retType[0] == '@');
            QXAppendLog([NSString stringWithFormat:@"%@ outboundMode returnType=%s (isObj=%d)",
                         NSStringFromClass(cls), retType, gOutboundModeIsObject]);
            free(retType);
        }
    }

    Method updateMethod = class_getInstanceMethod(cls, @selector(updateOutboundMode:withCompletionHandler:));
    if (updateMethod) {
        char *argType = method_copyArgumentType(updateMethod, 2);
        if (argType) {
            gOutboundModeIsObject = (argType[0] == '@');
            QXAppendLog([NSString stringWithFormat:@"updateOutboundMode:withCompletionHandler: arg2=%s (isObj=%d)",
                         argType, gOutboundModeIsObject]);
            free(argType);
        }
    }

    Method startMethod = class_getInstanceMethod(cls, @selector(startTunnelWithOptions:completionHandler:));
    if (startMethod && !gOrigStartTunnel) {
        gOrigStartTunnel = (StartTunnelIMP)method_setImplementation(startMethod, (IMP)SwizzledStartTunnel);
    }

    QXAppendLog([NSString stringWithFormat:@"QXTunnelHook v1.0.7 ready on %@", NSStringFromClass(cls)]);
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
