#import "Core/SGCore.h"
#import "SGRGlass.h"
#import "SGRPass.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"LegacyUI_ECMCoreKit.CallToActionButton"), ^(UIView *button) {
        static char key;
        UIView *pane = objc_getAssociatedObject(button, &key);
        if (!button.window || CGRectIsEmpty(button.bounds)) return;
        if (SGIsVisibleColor(button.layer.backgroundColor)) {
            pane.alpha = 0;
        } else if (button.layer.borderWidth > 0 || pane) {
            button.layer.borderWidth = 0;
            SGRGlassCapsuleInside(button, &key, button.bounds.size, NO).alpha = 1;
        }
    });
}
