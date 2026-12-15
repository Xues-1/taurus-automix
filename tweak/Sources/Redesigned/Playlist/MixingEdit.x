#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRChips.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRRestyle.h"
#import "Redesigned/Kit/SGRSurface.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"_TtC27PlaylistMixing_MixingUIImplP33_06B7DF640CB5952209A38826F54A571A20MixingPlayButtonView"), ^(UIView *v) { SGRGlassFlatBox(v, YES); });
    SGRPassView(NSClassFromString(@"PlaylistMixing_MixingUIImpl.MixingBorderedButton"), ^(UIView *v) { SGRGlassFlatBox(v, NO); });
    SGRPassController(NSClassFromString(@"PlaylistMixing_MixingUIImpl.MixingEditViewController"), ^(UIViewController *c) {
        static char promo;
        SGRSurfaceIn(SGRFindByIdentifier(c.viewIfLoaded, @"MixingProductOptInPromo.Card", &promo), 16);
        SGRGlassIdentifiedControls(c.viewIfLoaded, @[@"MixingProductOptInPromo.PrimaryButton", @"MixingCurvesEditButton.Tertiary"]);
    });
}
