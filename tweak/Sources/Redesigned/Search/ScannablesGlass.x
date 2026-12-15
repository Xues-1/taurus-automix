#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRChips.h"
#import "Redesigned/Kit/SGRPass.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"Scannables_ScannablesImpl.ScannablesScanViewController"), ^(UIViewController *c) {
        SGRGlassIdentifiedControls(c.viewIfLoaded, @[@"scannablesScanningViewCloseButton", @"Components.UI.TertiaryButton"]);
    });
}
