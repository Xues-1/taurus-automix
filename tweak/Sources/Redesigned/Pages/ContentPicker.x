#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"AllBoarding_AllBoardingPlatformImpl.AllBoardingSearchBar"), ^(UIView *v) {
        if (![v isKindOfClass:UISearchBar.class]) return;
        UITextField *field = ((UISearchBar *)v).searchTextField;
        UIView *background = SGRChildOfClass(field, NSClassFromString(@"_UITextFieldImageBackgroundView"));
        if (background) background.alpha = 0;
        SGRGlassFlatBox(field, YES);
        field.textColor = UIColor.whiteColor;
        field.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    });
}
