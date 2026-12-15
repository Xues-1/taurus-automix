#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRGlass.h"
#import "Redesigned/Kit/SGRPass.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"_TtC19LegacyUI_ECMCoreKitP33_7AC6ABDB5A3E514EA5239D6986C3C90912EncoreButton"), ^(UIView *button) {
        if (!button.window || ![button.accessibilityIdentifier isEqual:@"Components.UI.ClearButton"]) return;
        for (UIView *row = button.superview; row; row = row.superview) {
            if ([row.accessibilityIdentifier isEqual:@"Components.UI.RecentItemRowSearch"]) {
                static char key;
                SGRGlassInside(button, &key, 32);
                break;
            }
        }
    });
}
