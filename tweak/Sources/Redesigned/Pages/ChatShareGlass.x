#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"
#import "Redesigned/Kit/SGRSurface.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"Campfire_SharePageImpl.ChatSharePageViewController"), ^(UIViewController *c) {
        SGRSheetSurface(c);
        SGRGlassIdentifiedControls(c.viewIfLoaded, @[@"Components.ChatShareHeader.Private.SearchField", @"Components.UI.ChatGroupInputSharePage"]);
    });
    SGRPassView(NSClassFromString(@"_TtCE16Encore_LayoutKitO16EncoreFoundation6Encore7ListRow"), ^(UIView *row) {
        NSString *ident = row.accessibilityIdentifier;
        if (![ident isEqual:@"Components.UI.ChatNewMessageRow"] && ![ident isEqual:@"CreateGroup.Row"] && ![ident isEqual:@"InviteLink.Row"]) return;
        SGForEachView(row, ^(UIView *v) {
            if ([v isMemberOfClass:UIView.class] && CGSizeEqualToSize(v.bounds.size, CGSizeMake(48, 48)) &&
                SGRChildOfClass(v, NSClassFromString(@"SPTEncoreIconView"))) SGRGlassFlatBox(v, YES);
        });
    });
}
