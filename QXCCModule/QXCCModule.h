#import <UIKit/UIKit.h>

@protocol CCUIContentModuleContentViewController <NSObject>
@property (nonatomic, readonly) CGFloat preferredExpandedContentHeight;
@optional
@property (nonatomic, readonly) CGFloat preferredExpandedContentWidth;
@property (nonatomic, readonly) BOOL providesOwnPlatter;
@property (nonatomic, readonly) BOOL shouldPerformHoverInteraction;
- (BOOL)shouldBeginTransitionToExpandedContentModule;
- (void)willBecomeActive;
- (void)willResignActive;
@end

@protocol CCUIContentModule <NSObject>
@optional
@property (nonatomic, readonly) UIViewController<CCUIContentModuleContentViewController> *contentViewController;
- (UIViewController<CCUIContentModuleContentViewController> *)contentViewControllerForContext:(id)context;
- (BOOL)expandsGridSizeClassesForAccessibility;
@end

@interface QXCCModule : NSObject <CCUIContentModule>
@end
