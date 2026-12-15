#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRGlass.h"
#import "Redesigned/Kit/SGRSurface.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"_TtCCE16Encore_ButtonKitO16EncoreFoundation6Encore6Button8Tertiary"), ^(UIView *v) {
        if (!v.window || CGRectIsEmpty(v.bounds)) return;
        NSString *ident = v.accessibilityIdentifier;
        if (![ident hasPrefix:@"Components.UI.PlaylistCreationHeaderRow."] && ![ident isEqual:@"Components.UI.OnboardingView.CloseButton"]) return;
        static char key;
        if ([ident hasSuffix:@".CancelButton"]) SGRGlassCapsuleInside(v, &key, CGSizeMake(v.bounds.size.width, 44), NO);
        else if ([ident hasSuffix:@".MoreOptionsButton"] || [ident hasSuffix:@".CloseButton"] ||
                 [ident hasSuffix:@".DismissButton"] || [ident hasSuffix:@".CloseChatButton"])
            SGRShowGlass(SGRGlassInside(v, &key, 44), v.alpha > 0.5);
    });
    SGRPassView(NSClassFromString(@"AIPlaylist_PlaylistCreationPageImpl.PlaylistCreationView"), ^(UIView *root) {
        SGForEachView(root, ^(UIView *v) {
            if ([v.accessibilityIdentifier isEqual:@"Components.UI.PromptsCarouselRow.CardButton"]) SGRSurfaceIn(v, 16);
            else if ([v.accessibilityIdentifier isEqual:@"Components.UI.ChatFooter.InputTextView"] && [v isKindOfClass:UITextView.class]) {
                SGRSurfaceIn(v.superview, v.superview.bounds.size.height / 2);
                ((UITextView *)v).textColor = UIColor.whiteColor;
            }
        });
    });
}
