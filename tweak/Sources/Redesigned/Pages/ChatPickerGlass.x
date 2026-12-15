#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    for (NSString *name in @[@"Campfire_ChatEntityPickerPageImpl.SearchQueryElementUI",
                              @"Campfire_ChatGifPickerPageImpl.ChatGifSearchElementUI",
                              @"Stickers_LyricsStickersPageImpl.LyricsStickerSearchElementUI"])
        SGRPassView(NSClassFromString(name), ^(UIView *root) {
            SGForEachView(root, ^(UIView *v) {
                if ([v isKindOfClass:UITextField.class] || [v.accessibilityIdentifier isEqual:@"Encore.Button.Tertiary"])
                    SGRGlassFlatBox(v, YES);
            });
        });
}
