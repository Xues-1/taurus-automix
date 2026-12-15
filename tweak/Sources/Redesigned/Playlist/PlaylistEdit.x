#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    for (NSString *name in @[@"_TtC27PlaylistEditing_ElementsKitP33_9302ABB944D0C54680A2FE2D6926E6C820ToolbarContainerView",
                              @"_TtC27PlaylistEditing_ElementsKitP33_7FBA20123D4700488C697171FEE3067013PillStackView"])
        SGRPassView(NSClassFromString(name), ^(UIView *row) {
            SGRGlassIdentifiedControls(row, @[@"Encore.Button.Primary", @"Encore.Button.Secondary"]);
        });
}
