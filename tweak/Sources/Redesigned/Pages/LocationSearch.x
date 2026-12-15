#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"
#import "Redesigned/Kit/SGRRestyle.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"LiveEvents_LiveEventsImpl.LocationSearchViewController"), ^(UIViewController *c) {
        static char key;
        UIView *header = SGRFindByIdentifier(c.viewIfLoaded, @"Components.UI.LocationHeaderSearch", &key);
        if (header) SGRGlassIdentifiedControls(header, @[@"Components.Header.UI.Toolbar.SearchField", @"Encore.Button.Tertiary"]);
    });
}
