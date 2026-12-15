#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRChips.h"
#import "Redesigned/Kit/SGRRestyle.h"
#import "Redesigned/Kit/SGRPass.h"

static void dressField(UIView *container) {
    if (!container.window) return;
    for (UIView *wrapper in container.subviews) {
        for (UIView *fill in wrapper.subviews) {
            if (![fill isMemberOfClass:UIView.class] || fill.bounds.size.width < 100 || fill.layer.cornerRadius <= 0) continue;
            SGRGlassFlatBox(fill, YES);
            SGForEachView(wrapper, ^(UIView *other) {
                if (![other isDescendantOfView:fill] && [other isKindOfClass:UIButton.class]) SGRGlassFlatBox(other, YES);
            });
            return;
        }
    }
}

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"_TtC18Search_FeatureImpl20HeaderViewController"), ^(UIViewController *page) {
        static char field;
        UIView *root = page.viewIfLoaded;
        if (!root.window) return;
        root.opaque = NO;
        root.backgroundColor = UIColor.clearColor;
        dressField(SGRFindByIdentifier(root, @"SearchBarSearch", &field));
    });
    SGRPassView(NSClassFromString(@"_TtC13Search_ECMKitP33_4AAD529A9116A2BD7185A1FC1B0C084527MultilineSearchBarContainer"), ^(UIView *v) {
        if ([v.accessibilityIdentifier isEqual:@"SearchBarSearch"]) dressField(v);
    });
}
