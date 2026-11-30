#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <unistd.h>
#import <uuid/uuid.h>

static NSString *const kQXBundleIdentifier = @"com.crossutility.quantumult-x";

typedef void *ne_session_t;
typedef ne_session_t (*ne_session_create_fn)(uuid_t serviceID, int sessionConfigType);
typedef void (*ne_session_start_fn)(ne_session_t session);
typedef void (*ne_session_stop_fn)(ne_session_t session);
typedef void (*ne_session_release_fn)(ne_session_t session);
typedef void (*ne_session_get_status_fn)(ne_session_t session, dispatch_queue_t queue, void (^handler)(int status));

@interface NEConfigurationManager : NSObject
+ (instancetype)sharedManager;
+ (instancetype)sharedManagerForAllUsers;
- (void)loadConfigurationsWithCompletionQueue:(dispatch_queue_t)queue
                                      handler:(void (^)(NSArray *configurations, NSError *error))handler;
- (void)saveConfiguration:(id)configuration
      withCompletionQueue:(dispatch_queue_t)queue
                  handler:(void (^)(NSError *error))handler;
@end

static NSString *StatusString(int status) {
    switch (status) {
        case 2:
        case 4:
            return @"connecting";
        case 3:
            return @"connected";
        case 5:
            return @"disconnecting";
        case 1:
        default:
            return @"disconnected";
    }
}

static id FindQXConfig(NSArray *configurations, BOOL debugMode) {
    id fallbackConfig = nil;

    for (id config in configurations) {
        NSString *appID = nil;
        NSString *name = nil;
        NSString *providerBundle = nil;
        NSUUID *identifier = nil;
        NSNumber *enabled = nil;
        NSNumber *onDemand = nil;
        NSArray *onDemandRules = nil;

        @try { appID = [config valueForKey:@"application"]; } @catch (NSException *e) {}
        @try { name = [config valueForKey:@"name"]; } @catch (NSException *e) {}
        @try { identifier = [config valueForKey:@"identifier"]; } @catch (NSException *e) {}
        @try {
            id vpn = [config valueForKey:@"VPN"];
            enabled = [vpn valueForKey:@"enabled"];
            onDemand = [vpn valueForKey:@"onDemandEnabled"];
            onDemandRules = [vpn valueForKey:@"onDemandRules"];
            id proto = [vpn valueForKey:@"protocol"];
            providerBundle = [proto valueForKey:@"providerBundleIdentifier"];
        } @catch (NSException *e) {}

        if (debugMode) {
            fprintf(stderr, "config: id=%s app=%s name=%s provider=%s enabled=%d onDemand=%d rules=%lu\n",
                    identifier.UUIDString.UTF8String ?: "(nil)",
                    appID.UTF8String ?: "(nil)",
                    name.UTF8String ?: "(nil)",
                    providerBundle.UTF8String ?: "(nil)",
                    enabled.intValue,
                    onDemand.intValue,
                    (unsigned long)onDemandRules.count);
        }

        if (![identifier isKindOfClass:[NSUUID class]]) {
            continue;
        }

        if ([appID isKindOfClass:[NSString class]] && [appID isEqualToString:kQXBundleIdentifier]) {
            return config;
        }
        if ([providerBundle isKindOfClass:[NSString class]] &&
            [providerBundle rangeOfString:@"quantumult" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return config;
        }
        if (!fallbackConfig && [name isKindOfClass:[NSString class]] &&
            [name rangeOfString:@"quantumult" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            fallbackConfig = config;
        }
    }

    return fallbackConfig;
}

static NSError *SaveConfigSync(NEConfigurationManager *manager, id config, dispatch_queue_t q) {
    if (![manager respondsToSelector:@selector(saveConfiguration:withCompletionQueue:handler:)]) {
        return nil;
    }
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSError *saveErr = nil;
    [manager saveConfiguration:config withCompletionQueue:q handler:^(NSError *error) {
        saveErr = error;
        dispatch_semaphore_signal(sem);
    }];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
    return saveErr;
}

static int QueryStatusSync(ne_session_get_status_fn p_get_status, ne_session_t session, dispatch_queue_t q) {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block int statusOut = 1;
    p_get_status(session, q, ^(int status) {
        statusOut = status;
        dispatch_semaphore_signal(sem);
    });
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    return statusOut;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *cmd = (argc > 1) ? [NSString stringWithUTF8String:argv[1]] : @"status";
        BOOL debugMode = [cmd isEqualToString:@"debug"];

        dlopen("/System/Library/Frameworks/NetworkExtension.framework/NetworkExtension", RTLD_NOW);
        void *handle = dlopen("/usr/lib/system/libsystem_networkextension.dylib", RTLD_NOW);
        if (!handle) handle = RTLD_DEFAULT;

        ne_session_create_fn p_create = (ne_session_create_fn)dlsym(handle, "ne_session_create");
        ne_session_start_fn p_start = (ne_session_start_fn)dlsym(handle, "ne_session_start");
        ne_session_stop_fn p_stop = (ne_session_stop_fn)dlsym(handle, "ne_session_stop");
        ne_session_release_fn p_release = (ne_session_release_fn)dlsym(handle, "ne_session_release");
        ne_session_get_status_fn p_get_status = (ne_session_get_status_fn)dlsym(handle, "ne_session_get_status");

        if (!p_create || !p_start || !p_stop || !p_get_status) {
            printf("error:missing_symbols\n");
            return 1;
        }

        Class mgrClass = NSClassFromString(@"NEConfigurationManager");
        NEConfigurationManager *manager = nil;
        if ([mgrClass respondsToSelector:@selector(sharedManagerForAllUsers)]) {
            manager = [mgrClass sharedManagerForAllUsers];
        } else if ([mgrClass respondsToSelector:@selector(sharedManager)]) {
            manager = [mgrClass sharedManager];
        }

        if (!manager) {
            printf("error:no_manager\n");
            return 1;
        }

        dispatch_queue_t q = dispatch_queue_create("com.conrad2379.qxctl", DISPATCH_QUEUE_SERIAL);
        dispatch_semaphore_t loadSem = dispatch_semaphore_create(0);
        __block NSArray *loadedConfigs = nil;
        __block NSError *loadError = nil;

        [manager loadConfigurationsWithCompletionQueue:q handler:^(NSArray *configurations, NSError *error) {
            loadedConfigs = configurations;
            loadError = error;
            dispatch_semaphore_signal(loadSem);
        }];

        if (dispatch_semaphore_wait(loadSem, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC)) != 0) {
            printf("error:load_timeout\n");
            return 1;
        }

        if (loadError) {
            printf("error:load_failed:%s\n", loadError.localizedDescription.UTF8String);
            return 1;
        }

        id qxConfig = FindQXConfig(loadedConfigs, debugMode);
        if (!qxConfig) {
            printf("not_found\n");
            return 2;
        }

        NSUUID *qxUUID = [qxConfig valueForKey:@"identifier"];
        uuid_t uuidBytes;
        [qxUUID getUUIDBytes:uuidBytes];
        ne_session_t session = p_create(uuidBytes, 1);
        if (!session) {
            printf("error:session_create_failed\n");
            return 1;
        }

        int currentStatus = QueryStatusSync(p_get_status, session, q);
        BOOL shouldStop = [cmd isEqualToString:@"stop"] ||
                          ([cmd isEqualToString:@"toggle"] && (currentStatus == 3 || currentStatus == 2 || currentStatus == 4));
        BOOL shouldStart = [cmd isEqualToString:@"start"] ||
                           ([cmd isEqualToString:@"toggle"] && !shouldStop);

        if ([cmd isEqualToString:@"status"] || debugMode) {
            printf("%s\n", StatusString(currentStatus).UTF8String);
        } else if (shouldStop) {
            @try {
                id vpn = [qxConfig valueForKey:@"VPN"];
                NSNumber *onDemand = [vpn valueForKey:@"onDemandEnabled"];
                if (onDemand.boolValue) {
                    [vpn setValue:@NO forKey:@"onDemandEnabled"];
                    NSError *err = SaveConfigSync(manager, qxConfig, q);
                    if (err) {
                        fprintf(stderr, "save(disable onDemand) err: %s\n", err.localizedDescription.UTF8String);
                    }
                }
            } @catch (NSException *e) {}

            p_stop(session);
            for (int i = 0; i < 8; i++) {
                usleep(150000);
                currentStatus = QueryStatusSync(p_get_status, session, q);
                if (currentStatus == 1) break;
            }
            printf("%s\n", StatusString(currentStatus).UTF8String);
        } else if (shouldStart) {
            BOOL saved = NO;
            @try {
                id vpn = [qxConfig valueForKey:@"VPN"];
                NSNumber *enabled = [vpn valueForKey:@"enabled"];
                NSNumber *onDemand = [vpn valueForKey:@"onDemandEnabled"];
                NSArray *onDemandRules = [vpn valueForKey:@"onDemandRules"];

                BOOL needsSave = NO;
                if (!enabled.boolValue) {
                    [vpn setValue:@YES forKey:@"enabled"];
                    needsSave = YES;
                }
                // Restore On-Demand if Quantumult X has On-Demand rules configured
                if (onDemandRules.count > 0 && !onDemand.boolValue) {
                    [vpn setValue:@YES forKey:@"onDemandEnabled"];
                    needsSave = YES;
                }
                if (needsSave) {
                    NSError *err = SaveConfigSync(manager, qxConfig, q);
                    if (err) {
                        fprintf(stderr, "save(enable vpn) err: %s\n", err.localizedDescription.UTF8String);
                    } else {
                        saved = YES;
                    }
                }
            } @catch (NSException *e) {}

            if (saved) {
                usleep(250000);
            }

            p_start(session);
            for (int i = 0; i < 12; i++) {
                usleep(200000);
                currentStatus = QueryStatusSync(p_get_status, session, q);
                if (currentStatus == 3) break;
            }
            printf("%s\n", StatusString(currentStatus).UTF8String);
        }

        if (p_release) {
            p_release(session);
        }
        return 0;
    }
}
