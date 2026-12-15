#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRSurface.h"
#import "Redesigned/Kit/SGRRestyle.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    Class container = NSClassFromString(@"PodcastInteractivity_BottomSheetKit.BottomSheetContainerView");
    for (NSString *name in @[@"PodcastInteractivity_CommentsImpl.CommentsLoadingViewController",
                              @"PodcastInteractivity_CommentsImpl.CommentsViewController"])
        SGRPassController(NSClassFromString(name), ^(UIViewController *c) {
            if (!SGUseLegacyGlass()) return;
            for (UIView *v = c.viewIfLoaded; v; v = v.superview) {
                if (![v isKindOfClass:container]) continue;
                SGRClearSheetBands(v, v.bounds.size.width);
                SGRSurfaceIn(v, v.layer.cornerRadius ?: 28);
                SGRGlassIdentifiedControls(v, @[@"comment-sheet-close-button"]);
                break;
            }
        });
    SGRPassView(NSClassFromString(@"_TtCOOO27PodcastInteractivity_ECMKit14CommentsFooter2UI7Private8FieldRow"), ^(UIView *row) {
        if (!SGUseLegacyGlass()) return;
        UIView *field = SGRFindByIdentifier(row, @"comment-textfield-footer", NULL);
        if ([field isKindOfClass:UITextView.class]) SGRSurfaceIn(field, field.bounds.size.height / 2);
    });
    SGRPassView(NSClassFromString(@"_TtC18EmojiPicker_ECMKitP33_BC61FCBCFDC833005626E852F5E9987120ReactionRowContainer"), ^(UIView *row) {
        if (!SGUseLegacyGlass()) return;
        for (UIView *fill in row.subviews)
            if ([fill isMemberOfClass:UIView.class] && fill.layer.cornerRadius > 0 && SGRChildOfClass(fill, UIScrollView.class))
                SGRSurfaceIn(fill, fill.layer.cornerRadius);
    });
    SGRPassView(NSClassFromString(@"EncoreConsumerMobile_BaseKit.NavChipView"), ^(UIView *v) {
        if (![v.accessibilityIdentifier hasPrefix:@"Components.UI.NavChip."] || !SGUseLegacyGlass()) return;
        for (UIView *p = v.superview; p; p = p.superview) {
            if (![p.accessibilityIdentifier isEqual:@"Components.UI.NavigationChips"]) continue;
            for (UIView *fill in v.subviews)
                if ([fill isMemberOfClass:UIView.class] && fill.layer.cornerRadius > 0 && CGSizeEqualToSize(fill.bounds.size, v.bounds.size))
                    SGRGlassFlatBox(fill, NO);
            break;
        }
    });
}
