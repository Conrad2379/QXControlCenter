#import "QXCCModule.h"
#import "QXCCContentViewController.h"

@interface QXCCModule ()
@property (nonatomic, strong) QXCCContentViewController *contentVC;
@end

@implementation QXCCModule

- (QXCCContentViewController *)_sharedContentViewController {
    if (!self.contentVC) {
        self.contentVC = [[QXCCContentViewController alloc] init];
    }
    return self.contentVC;
}

- (UIViewController<CCUIContentModuleContentViewController> *)contentViewController {
    return [self _sharedContentViewController];
}

- (UIViewController<CCUIContentModuleContentViewController> *)contentViewControllerForContext:(id)context {
    return [self _sharedContentViewController];
}

- (BOOL)expandsGridSizeClassesForAccessibility {
    return NO;
}

@end
