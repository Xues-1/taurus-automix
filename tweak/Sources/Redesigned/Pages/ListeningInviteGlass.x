#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    Class invite = NSClassFromString(@"_TtGC13Element_UIKit11ElementViewVV29ListeningActivity_ElementsKit25InviteCarouselItemElement5PropsVS2_5StateOS2_5Event_");
    SGRPassView(invite, ^(UIView *root) {
        SGForEachView(root, ^(UIView *v) {
            if ([v isMemberOfClass:UIView.class] && CGSizeEqualToSize(v.bounds.size, CGSizeMake(56, 56)) &&
                SGRChildOfClass(v, NSClassFromString(@"SPTEncoreIconView"))) SGRGlassFlatBox(v, NO);
        });
    });
}
