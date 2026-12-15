#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRChips.h"
#import "Redesigned/Kit/SGRPass.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    for (NSString *name in @[@"AccountSwitching_AccountSwitchingUIImpl.AddAccountCell",
                              @"AccountSwitching_AccountPickerImpl.AccountPickerAddAccountTableViewCell"])
        SGRPassView(NSClassFromString(name), ^(UIView *row) {
            static char key;
            if (!row.window) return;
            UIView *disc = SGFindRemembered(row, &key, ^BOOL(UIView *v) {
                CGSize size = v.bounds.size;
                return [v isMemberOfClass:UIView.class] && size.width >= 30 && size.width <= 80 &&
                    fabs(size.height - size.width) <= 0.5 && fabs(v.layer.cornerRadius - size.height / 2) < 1;
            });
            SGRGlassFlatBox(disc, YES);
        });
    SGRPassView(NSClassFromString(@"AccountSwitching_AccountSwitchingUIImpl.FacepileEntryView"), ^(UIView *entry) {
        SGForEachView(entry, ^(UIView *v) {
            if ([v isKindOfClass:NSClassFromString(@"_TtCE14Encore_FaceKitO16EncoreFoundation6Encore16FacepileIconView")])
                SGRGlassFlatBox(v, YES);
        });
    });
}
