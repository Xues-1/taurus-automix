#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"ShowPage_ShowSearchPageImpl.ShowSearchViewController"), ^(UIViewController *c) {
        SGRGlassIdentifiedControls(c.viewIfLoaded, @[@"Components.SearchHeader.Private.SearchField",
                                                     @"Components.SearchHeader.Private.CancelButton"]);
    });
}
