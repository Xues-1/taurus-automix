#import "Core/SGCore.h"
#import "SGRChips.h"
#import "SGRGlass.h"
#import "SGRPass.h"

static char kCapsule;

void SGRGlassFlatBox(UIView *view, BOOL prominent) {
    if (!view.window || CGRectIsEmpty(view.bounds)) return;
    if (view.layer.backgroundColor) view.backgroundColor = UIColor.clearColor;
    view.opaque = NO;
    SGRGlassCapsuleInside(view, &kCapsule, view.bounds.size, prominent);
}

void SGRGlassEncoreChip(UIView *chip) {
    UIView *fill = SGRChildOfClass(chip, NSClassFromString(@"_TtCE15Encore_ChipsKitO16EncoreFoundation6Encore8PillView"));
    if (!fill) return;
    UIColor *color = fill.backgroundColor;
    if (color && CGColorGetAlpha(color.CGColor) >= 0.95) fill.backgroundColor = [color colorWithAlphaComponent:0.62];
    else if (color && CGColorGetAlpha(color.CGColor) < 0.3) fill.backgroundColor = nil;
    SGRGlassFlatBox(chip, NO);
}

void SGRGlassIdentifiedControls(UIView *root, NSArray<NSString *> *identifiers) {
    if (!root.window) return;
    SGForEachView(root, ^(UIView *view) {
        if (view.accessibilityIdentifier && [identifiers containsObject:view.accessibilityIdentifier]) SGRGlassFlatBox(view, NO);
    });
}
