#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRChips.h"
#import "Redesigned/Kit/SGRPass.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    for (NSString *name in @[@"QuickScroll_CommonImpl.QuickScrollIndicator", @"QuickScroll_CommonImpl.QuickScrollHandle"])
        SGRPassView(NSClassFromString(name), ^(UIView *v) { SGRGlassFlatBox(v, NO); });
}
