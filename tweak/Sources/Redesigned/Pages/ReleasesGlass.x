#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRGlass.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    for (NSString *name in @[@"EncoreConsumerMobile_BaseKit.FilterChipView",
            @"_TtC28EncoreConsumerMobile_BaseKitP33_0DE25E4485417E35B7827869974977D613ClearChipView"])
        SGRPassView(NSClassFromString(name), ^(UIView *v) {
            if (!v.window || CGRectIsEmpty(v.bounds)) return;
            for (UIView *up = v.superview; up; up = up.superview) {
                NSString *identifier = up.accessibilityIdentifier;
                if (![identifier isEqual:@"Components.UI.FilterChips"] && ![identifier isEqual:@"Components.UI.FiltersView"] &&
                    ![up isKindOfClass:NSClassFromString(@"_TtC21YourLibrary_CommonKit35YourLibraryHeaderContentFiltersView")]) continue;
                static char key;
                UIView *pane = SGRGlassCapsuleInside(v, &key, v.bounds.size, NO);
                for (UIView *fill in v.subviews) {
                    if (fill == pane || ![fill isMemberOfClass:UIView.class] || fill.layer.cornerRadius <= 0 ||
                        !CGSizeEqualToSize(fill.bounds.size, v.bounds.size)) continue;
                    UIColor *color = fill.backgroundColor ?: (fill.layer.backgroundColor ? [UIColor colorWithCGColor:fill.layer.backgroundColor] : nil);
                    CGFloat alpha = color ? CGColorGetAlpha(color.CGColor) : 0;
                    if (alpha >= 0.95) fill.backgroundColor = [color colorWithAlphaComponent:0.62];
                    else if (alpha > 0 && alpha < 0.3) fill.backgroundColor = nil;
                }
                break;
            }
        });
}
