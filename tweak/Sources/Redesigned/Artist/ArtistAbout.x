#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRSurface.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"_TtC22CreatorElements_ECMKitP33_FB046894CC455ACDB6DE84F3134A9A6E26CreatorBiographyCardLayout"), ^(UIView *card) {
        if (!card.window) return;
        for (UIView *caption in card.subviews) {
            if (![caption isMemberOfClass:UIView.class] || caption.frame.origin.y < card.bounds.size.height * 0.45 ||
                caption.bounds.size.height < 75 || fabs(caption.bounds.size.width - card.bounds.size.width) > 2) continue;
            SGRSurfaceIn(caption, 22);
            SGRGlassIdentifiedControls(caption, @[@"Curation.FollowButtonElementKit.FollowButton"]);
        }
    });
}
