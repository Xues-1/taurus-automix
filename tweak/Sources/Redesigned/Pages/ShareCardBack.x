#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"Stickers_EnhancedShareCardPageImpl.EnhancedShareCardViewController"), ^(UIViewController *c) {
        UIView *root = c.viewIfLoaded;
        SGForEachView(root, ^(UIView *v) {
            if (![v.accessibilityIdentifier isEqual:@"Encore.Button.Tertiary"] || !CGSizeEqualToSize(v.bounds.size, CGSizeMake(48, 48))) return;
            CGPoint location = [v convertPoint:CGPointZero toView:root];
            if (location.x <= 50 && location.y <= 150) SGRGlassFlatBox(v, NO);
        });
    });
}
