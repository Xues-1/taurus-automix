#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRChips.h"
#import "Redesigned/Kit/SGRPass.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    Class filters = NSClassFromString(@"Stickers_LyricsStickersPageImpl.FilterChipsView");
    Class recents = NSClassFromString(@"Recents_RecentsPageImpl.RecentsViewController");
    Class genre = NSClassFromString(@"Browse_GenrePageImpl.GenrePageViewController");
    SGRPassView(NSClassFromString(@"_TtC20Browse_GenrePageImpl10HeaderView"), ^(UIView *header) {
        if (!header.window) return;
        if (SGIsBaseSurface(header.layer.backgroundColor)) header.backgroundColor = UIColor.clearColor;
        for (UIView *sub in header.subviews)
            if ([sub isKindOfClass:NSClassFromString(@"_TtCE25Reprise_DecorativeViewKitO15Reprise_CoreKit7Reprise16GradientFillView")]) sub.alpha = 0;
    });
    SGRPassView(NSClassFromString(@"_TtCE15Encore_ChipsKitO16EncoreFoundation6Encore8ChipView"), ^(UIView *chip) {
        if (!chip.window) return;
        for (UIResponder *r = chip.superview; r; r = r.nextResponder) {
            if ([r isKindOfClass:filters] || [r isKindOfClass:recents] || [r isKindOfClass:genre]) {
                SGRGlassEncoreChip(chip);
                break;
            }
            if ([r isKindOfClass:UIViewController.class]) break;
        }
    });
}
