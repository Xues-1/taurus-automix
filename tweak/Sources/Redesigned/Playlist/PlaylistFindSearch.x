#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRChips.h"
#import "Redesigned/Kit/SGRPass.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"SPTSearchBar"), ^(UIView *bar) {
        if (![bar isKindOfClass:UISearchBar.class] || ![bar.accessibilityIdentifier isEqual:@"PL.SearchViewController.SearchBar"]) return;
        UIView *field = ((UISearchBar *)bar).searchTextField;
        SGForEachView(bar, ^(UIView *view) {
            if ([view isKindOfClass:NSClassFromString(@"_UISearchBarSearchFieldBackgroundView")])
                SGRGlassFlatBox(view, NO);
            else if ([view isKindOfClass:NSClassFromString(@"_UISearchBarBackground")]) view.alpha = 0;
            else if ([view isKindOfClass:UIButton.class] && ![view isDescendantOfView:field]) SGRGlassFlatBox(view, NO);
        });
    });
}
