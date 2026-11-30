#import <Foundation/Foundation.h>
#import <NetworkExtension/NetworkExtension.h>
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

static NSString *const kDefaultsKeyDirect       = @"qxcc_learned_payload_direct";
static NSString *const kDefaultsKeyGlobal       = @"qxcc_learned_payload_proxy";
static NSString *const kDefaultsKeyRule         = @"qxcc_learned_payload_filter";
static NSString *const kDefaultsKeyLast         = @"qxcc_last_mode";
static NSString *const kDefaultsKeyStartOptions = @"qxcc_saved_start_options";

static __weak NEPacketTunnelProvider *gActiveTunnelProvider = nil;
static BOOL gIsReplayingFromCC = NO;

typedef void (*StartTunnelIMP)(id, SEL, NSDictionary *, void (^)(NSError *));
typedef void (*HandleAppMessageIMP)(id, SEL, NSData *, void (^)(NSData *));

static StartTunnelIMP gOrigStartTunnel = NULL;
static HandleAppMessageIMP gOrigHandleAppMessage = NULL;

static NSString *QXLogFilePath(void) {
    NSArray<NSString *> *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
    NSString *dir = caches.firstObject ?: NSTemporaryDirectory();
    return [dir stringByAppendingPathComponent:@"qxcc_dump.log"];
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

static void QXDumpRelevantMethods(Class cls, BOOL dumpAll) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    NSMutableArray<NSString *> *matched = [NSMutableArray array];
    NSArray<NSString *> *keywords = @[@"mode", @"direct", @"proxy", @"filter", @"running", @"policy", @"group", @"message", @"start", @"stop", @"tunnel", @"switch", @"reload"];

    for (unsigned int i = 0; i < count; i++) {
        NSString *selName = NSStringFromSelector(method_getName(methods[i]));
        if (dumpAll) {
            [matched addObject:selName];
        } else {
            NSString *lower = [selName lowercaseString];
            for (NSString *kw in keywords) {
                if ([lower containsString:kw]) {
                    [matched addObject:selName];
                    break;
                }
            }
        }
    }
    free(methods);

    if (matched.count > 0) {
        QXAppendLog([NSString stringWithFormat:@"CLASS %@ methods(%lu): %@",
                     NSStringFromClass(cls), (unsigned long)matched.count,
                     [matched componentsJoinedByString:@", "]]);
    }
}

static NSString *QXSummarizePayload(NSData *data, NSArray<NSString *> **outStrings) {
    if (!data || data.length == 0) return @"<empty>";

    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                         options:NSPropertyListImmutable
                                                          format:NULL
                                                           error:nil];
    if ([plist isKindOfClass:[NSDictionary class]]) {
        NSMutableArray<NSString *> *strings = [NSMutableArray array];
        id objects = plist[@"$objects"];
        if ([objects isKindOfClass:[NSArray class]]) {
            for (id obj in objects) {
                if ([obj isKindOfClass:[NSString class]]) {
                    [strings addObject:obj];
                } else if ([obj isKindOfClass:[NSNumber class]]) {
                    [strings addObject:[obj stringValue]];
                }
            }
            if (outStrings) *outStrings = strings;
            return [NSString stringWithFormat:@"bplist($objects=%@)", [strings componentsJoinedByString:@", "]];
        }
        return [NSString stringWithFormat:@"plist(%@)", plist];
    }

    NSString *utf8 = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (utf8) {
        if (outStrings) *outStrings = @[utf8];
        return [NSString stringWithFormat:@"utf8(%@)", utf8];
    }

    return [NSString stringWithFormat:@"<binary %lu bytes>", (unsigned long)data.length];
}

static void QXLearnPayloadIfApplicable(NSData *messageData) {
    if (!messageData || messageData.length == 0) return;

    NSArray<NSString *> *extracted = nil;
    NSString *summary = QXSummarizePayload(messageData, &extracted);

    // Skip 1-second tunnel-info heartbeat spam
    if ([summary containsString:@"tunnel-info"]) {
        return;
    }

    QXAppendLog([NSString stringWithFormat:@"handleAppMessage (%lu bytes): %@",
                 (unsigned long)messageData.length, summary]);
}

static void QXReplayModeCommand(NSString *modeKey) {
    NEPacketTunnelProvider *provider = gActiveTunnelProvider;
    if (!provider) {
        QXAppendLog([NSString stringWithFormat:@"Cannot switch to %@: no active tunnel provider", modeKey]);
        return;
    }

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSData *payload = nil;
    if ([modeKey isEqualToString:@"direct"]) {
        payload = [defaults dataForKey:kDefaultsKeyDirect];
    } else if ([modeKey isEqualToString:@"proxy"]) {
        payload = [defaults dataForKey:kDefaultsKeyGlobal];
    } else if ([modeKey isEqualToString:@"filter"]) {
        payload = [defaults dataForKey:kDefaultsKeyRule];
    }

    if (!payload) {
        QXAppendLog([NSString stringWithFormat:@"Mode '%@' requested (pending direct method hook)", modeKey]);
        return;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        gIsReplayingFromCC = YES;
        [provider handleAppMessage:payload completionHandler:^(NSData *responseData) {
            gIsReplayingFromCC = NO;
            QXPostStateNotification(modeKey);
        }];
    });
}

static void QXDarwinCmdCallback(CFNotificationCenterRef center,
                                void *observer,
                                CFNotificationName name,
                                const void *object,
                                CFDictionaryRef userInfo) {
    if (!name) return;

    if (CFEqual(name, kQXCmdDirect)) {
        QXReplayModeCommand(@"direct");
    } else if (CFEqual(name, kQXCmdGlobal)) {
        QXReplayModeCommand(@"proxy");
    } else if (CFEqual(name, kQXCmdRule)) {
        QXReplayModeCommand(@"filter");
    } else if (CFEqual(name, kQXCmdQuery)) {
        NSString *lastMode = [[NSUserDefaults standardUserDefaults] stringForKey:kDefaultsKeyLast];
        if (lastMode) {
            QXPostStateNotification(lastMode);
        }
    }
}

static void SwizzledStartTunnel(id self, SEL _cmd, NSDictionary *options, void (^completionHandler)(NSError *)) {
    gActiveTunnelProvider = (NEPacketTunnelProvider *)self;
    QXAppendLog([NSString stringWithFormat:@"startTunnelWithOptions on %@, options=%@",
                 NSStringFromClass([self class]), options]);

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
                QXAppendLog(@"Saved startTunnel options");
            }
        } @catch (NSException *e) {}
    } else {
        NSData *savedData = [defaults dataForKey:kDefaultsKeyStartOptions];
        if (savedData) {
            @try {
                id savedOptions = [NSPropertyListSerialization propertyListWithData:savedData
                                                                            options:NSPropertyListImmutable
                                                                             format:NULL
                                                                              error:nil];
                if ([savedOptions isKindOfClass:[NSDictionary class]] && [savedOptions count] > 0) {
                    effectiveOptions = (NSDictionary *)savedOptions;
                    QXAppendLog([NSString stringWithFormat:@"Injected saved startTunnel options: %@", savedOptions]);
                }
            } @catch (NSException *e) {}
        }
    }

    void (^wrappedCompletion)(NSError *) = ^(NSError *error) {
        QXAppendLog([NSString stringWithFormat:@"startTunnel completion error=%@", error ?: @"nil (SUCCESS)"]);
        if (completionHandler) {
            completionHandler(error);
        }
    };

    if (gOrigStartTunnel) {
        gOrigStartTunnel(self, _cmd, effectiveOptions, wrappedCompletion);
    }
}

static void SwizzledHandleAppMessage(id self, SEL _cmd, NSData *messageData, void (^completionHandler)(NSData *)) {
    gActiveTunnelProvider = (NEPacketTunnelProvider *)self;
    if (!gIsReplayingFromCC) {
        QXLearnPayloadIfApplicable(messageData);
    }
    if (gOrigHandleAppMessage) {
        gOrigHandleAppMessage(self, _cmd, messageData, completionHandler);
    }
}

static void QXInstallTunnelHooks(void) {
    Class baseClass = objc_getClass("NEPacketTunnelProvider");
    if (!baseClass) return;

    int numClasses = objc_getClassList(NULL, 0);
    if (numClasses <= 0) return;

    Class *classes = (Class *)malloc(sizeof(Class) * (size_t)numClasses);
    if (!classes) return;

    numClasses = objc_getClassList(classes, numClasses);
    for (int i = 0; i < numClasses; i++) {
        Class cls = classes[i];
        NSString *clsName = NSStringFromClass(cls);

        // Dump QTX* classes to discover exact running_mode switching methods
        if ([clsName hasPrefix:@"QTX"] || [clsName containsString:@"TunnelProvider"] || [clsName containsString:@"PacketTunnel"]) {
            if (![clsName hasPrefix:@"NE"]) {
                QXDumpRelevantMethods(cls, [clsName containsString:@"TunnelProvider"] || [clsName containsString:@"PacketTunnel"]);
            }
        }

        if ([clsName hasPrefix:@"NE"]) {
            continue;
        }

        Class superCls = class_getSuperclass(cls);
        while (superCls) {
            if (superCls == baseClass) {
                Method startMethod = class_getInstanceMethod(cls, @selector(startTunnelWithOptions:completionHandler:));
                if (startMethod && !gOrigStartTunnel) {
                    gOrigStartTunnel = (StartTunnelIMP)method_setImplementation(startMethod, (IMP)SwizzledStartTunnel);
                }

                Method msgMethod = class_getInstanceMethod(cls, @selector(handleAppMessage:completionHandler:));
                if (msgMethod && !gOrigHandleAppMessage) {
                    gOrigHandleAppMessage = (HandleAppMessageIMP)method_setImplementation(msgMethod, (IMP)SwizzledHandleAppMessage);
                }

                QXAppendLog([NSString stringWithFormat:@"Hooked QX tunnel subclass: %@", clsName]);
                break;
            }
            superCls = class_getSuperclass(superCls);
        }
    }
    free(classes);
}

%ctor {
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier;
    if (!bundleID || ![bundleID hasPrefix:kQXBundlePrefix]) {
        return;
    }

    if (![bundleID isEqualToString:kQXBundlePrefix] && objc_getClass("NEPacketTunnelProvider")) {
        QXAppendLog([NSString stringWithFormat:@"QXTunnelHook v1.0.6 loaded in %@", bundleID]);
        QXInstallTunnelHooks();

        CFNotificationCenterRef center = CFNotificationCenterGetDarwinNotifyCenter();
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdDirect, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdGlobal, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdRule, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdQuery, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    }
}
