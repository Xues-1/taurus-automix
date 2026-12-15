#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"SPTWebViewControllerImplementation"), ^(UIViewController *c) {
        SGRGlassIdentifiedControls(c.navigationController.navigationBar, @[@"webviewcontroller-backbutton", @"webviewcontroller-forwardbutton"]);
    });
}
