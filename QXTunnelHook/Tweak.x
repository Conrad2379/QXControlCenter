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

static NSString *const kDefaultsKeyDirect = @"qxcc_learned_payload_direct";
static NSString *const kDefaultsKeyGlobal = @"qxcc_learned_payload_proxy";
static NSString *const kDefaultsKeyRule   = @"qxcc_learned_payload_filter";
static NSString *const kDefaultsKeyLast   = @"qxcc_last_mode";

static __weak NEPacketTunnelProvider *gActiveTunnelProvider = nil;
static BOOL gIsReplayingFromCC = NO;

typedef void (*StartTunnelIMP)(id, SEL, NSDictionary *, void (^)(NSError *));
typedef void (*HandleAppMessageIMP)(id, SEL, NSData *, void (^)(NSData *));

static StartTunnelIMP gOrigStartTunnel = NULL;
static HandleAppMessageIMP gOrigHandleAppMessage = NULL;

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

static NSString *QXHexStringFromData(NSData *data) {
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSMutableString *hex = [NSMutableString stringWithCapacity:data.length * 2];
    for (NSUInteger i = 0; i < data.length && i < 256; i++) {
        [hex appendFormat:@"%02x", bytes[i]];
    }
    if (data.length > 256) {
        [hex appendString:@"..."];
    }
    return hex;
}

static void QXAppendProbeLog(NSString *line) {
    NSLog(@"[QXCC-Probe] %@", line);
    @try {
        NSString *logPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"qxcc_probe.log"];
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

static NSString *QXDetectModeFromPayload(NSData *data) {
    if (!data || data.length == 0) return nil;

    NSString *utf8 = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!utf8) return nil;

    NSString *lower = [utf8 lowercaseString];
    if ([lower containsString:@"all_direct"]) {
        return @"direct";
    }
    if ([lower containsString:@"all_proxy"]) {
        return @"proxy";
    }
    if ([lower containsString:@"filter"] &&
        ([lower containsString:@"mode"] || [lower containsString:@"running"] || [lower containsString:@"action"] || data.length < 128)) {
        return @"filter";
    }
    return nil;
}

static void QXLearnPayloadIfApplicable(NSData *messageData) {
    if (!messageData || messageData.length == 0) return;

    NSString *utf8 = [[NSString alloc] initWithData:messageData encoding:NSUTF8StringEncoding];
    NSString *hex = QXHexStringFromData(messageData);
    QXAppendProbeLog([NSString stringWithFormat:@"handleAppMessage (%lu bytes) utf8=%@ hex=%@",
                      (unsigned long)messageData.length,
                      utf8 ?: @"<binary>",
                      hex]);

    NSString *detectedMode = QXDetectModeFromPayload(messageData);
    if (!detectedMode) return;

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([detectedMode isEqualToString:@"direct"]) {
        [defaults setObject:messageData forKey:kDefaultsKeyDirect];
    } else if ([detectedMode isEqualToString:@"proxy"]) {
        [defaults setObject:messageData forKey:kDefaultsKeyGlobal];
    } else if ([detectedMode isEqualToString:@"filter"]) {
        [defaults setObject:messageData forKey:kDefaultsKeyRule];
    }
    [defaults synchronize];

    QXAppendProbeLog([NSString stringWithFormat:@"Auto-learned payload for mode: %@", detectedMode]);
    QXPostStateNotification(detectedMode);
}

static void QXReplayModeCommand(NSString *modeKey) {
    NEPacketTunnelProvider *provider = gActiveTunnelProvider;
    if (!provider) {
        QXAppendProbeLog([NSString stringWithFormat:@"Cannot switch to %@: no active tunnel provider", modeKey]);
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
        QXAppendProbeLog([NSString stringWithFormat:@"Payload for '%@' not learned yet. Switch mode once inside Quantumult X to auto-learn.", modeKey]);
        return;
    }

    QXAppendProbeLog([NSString stringWithFormat:@"Replaying learned payload for mode '%@' (%lu bytes)", modeKey, (unsigned long)payload.length]);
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
    QXAppendProbeLog([NSString stringWithFormat:@"Captured active tunnel provider: %@", NSStringFromClass([self class])]);
    if (gOrigStartTunnel) {
        gOrigStartTunnel(self, _cmd, options, completionHandler);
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

                QXAppendProbeLog([NSString stringWithFormat:@"Hooked NEPacketTunnelProvider subclass: %@", NSStringFromClass(cls)]);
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

    // Only activate tunnel hooks inside the PacketTunnel extension process
    if (objc_getClass("NEPacketTunnelProvider")) {
        QXInstallTunnelHooks();

        CFNotificationCenterRef center = CFNotificationCenterGetDarwinNotifyCenter();
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdDirect, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdGlobal, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdRule, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        CFNotificationCenterAddObserver(center, NULL, QXDarwinCmdCallback, kQXCmdQuery, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
    }
}
