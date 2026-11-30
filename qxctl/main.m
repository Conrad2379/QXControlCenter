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

static NSUUID *FindQXConfigUUID(NSArray *configurations, BOOL debugMode) {
    NSUUID *fallbackUUID = nil;

    for (id config in configurations) {
        NSString *appID = nil;
        NSString *name = nil;
        NSString *providerBundle = nil;
        NSUUID *identifier = nil;

        @try { appID = [config valueForKey:@"application"]; } @catch (NSException *e) {}
        @try { name = [config valueForKey:@"name"]; } @catch (NSException *e) {}
        @try { identifier = [config valueForKey:@"identifier"]; } @catch (NSException *e) {}
        @try {
            id vpn = [config valueForKey:@"VPN"];
            id proto = [vpn valueForKey:@"protocol"];
            providerBundle = [proto valueForKey:@"providerBundleIdentifier"];
        } @catch (NSException *e) {}

        if (debugMode) {
            fprintf(stderr, "config: id=%s app=%s name=%s provider=%s\n",
                    identifier.UUIDString.UTF8String ?: "(nil)",
                    appID.UTF8String ?: "(nil)",
                    name.UTF8String ?: "(nil)",
                    providerBundle.UTF8String ?: "(nil)");
        }

        if (![identifier isKindOfClass:[NSUUID class]]) {
            continue;
        }

        if ([appID isKindOfClass:[NSString class]] && [appID isEqualToString:kQXBundleIdentifier]) {
            return identifier;
        }
        if ([providerBundle isKindOfClass:[NSString class]] &&
            [providerBundle rangeOfString:@"quantumult" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            return identifier;
        }
        if (!fallbackUUID && [name isKindOfClass:[NSString class]] &&
            [name rangeOfString:@"quantumult" options:NSCaseInsensitiveSearch].location != NSNotFound) {
            fallbackUUID = identifier;
        }
    }

    return fallbackUUID;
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

        NSUUID *qxUUID = FindQXConfigUUID(loadedConfigs, debugMode);
        if (!qxUUID) {
            printf("not_found\n");
            return 2;
        }

        uuid_t uuidBytes;
        [qxUUID getUUIDBytes:uuidBytes];
        ne_session_t session = p_create(uuidBytes, 1);
        if (!session) {
            printf("error:session_create_failed\n");
            return 1;
        }

        dispatch_semaphore_t statusSem = dispatch_semaphore_create(0);
        __block int currentStatus = 1;
        p_get_status(session, q, ^(int status) {
            currentStatus = status;
            dispatch_semaphore_signal(statusSem);
        });
        dispatch_semaphore_wait(statusSem, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));

        if ([cmd isEqualToString:@"status"] || debugMode) {
            printf("%s\n", StatusString(currentStatus).UTF8String);
        } else if ([cmd isEqualToString:@"start"]) {
            p_start(session);
            usleep(350000);
            printf("connecting\n");
        } else if ([cmd isEqualToString:@"stop"]) {
            p_stop(session);
            usleep(350000);
            printf("disconnected\n");
        } else if ([cmd isEqualToString:@"toggle"]) {
            if (currentStatus == 3 || currentStatus == 2 || currentStatus == 4) {
                p_stop(session);
                usleep(350000);
                printf("disconnected\n");
            } else {
                p_start(session);
                usleep(350000);
                printf("connecting\n");
            }
        }

        if (p_release) {
            p_release(session);
        }
        return 0;
    }
}
