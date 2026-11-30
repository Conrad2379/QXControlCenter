#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, QXVPNStatus) {
    QXVPNStatusInvalid = 0,
    QXVPNStatusDisconnected = 1,
    QXVPNStatusConnecting = 2,
    QXVPNStatusConnected = 3,
    QXVPNStatusReasserting = 4,
    QXVPNStatusDisconnecting = 5
};

typedef NS_ENUM(NSInteger, QXRunningMode) {
    QXRunningModeUnknown = 0,
    QXRunningModeDirect = 1,
    QXRunningModeGlobal = 2,
    QXRunningModeRule = 3
};

extern NSString *const QXVPNManagerStateDidChangeNotification;

@interface QXVPNManager : NSObject

@property (nonatomic, readonly) QXVPNStatus vpnStatus;
@property (nonatomic, readonly) QXRunningMode runningMode;
@property (nonatomic, readonly) BOOL hasValidConfiguration;

+ (instancetype)sharedManager;

- (void)refreshState;
- (void)toggleVPN;
- (void)switchToMode:(QXRunningMode)mode;

@end
