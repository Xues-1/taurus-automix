#import "Core/SGCore.h"
#import "SGRChips.h"
#import "SGRGlass.h"
#import "SGRPass.h"
#import "SGRTokens.h"

static char kCapsule;

void SGRGlassFlatBox(UIView *view, BOOL prominent) {
    if (!view.window || CGRectIsEmpty(view.bounds)) return;
    if (view.layer.backgroundColor) view.backgroundColor = UIColor.clearColor;
    view.opaque = NO;
    SGRGlassCapsuleInside(view, &kCapsule, view.bounds.size, prominent);
}

static void scanBackButton(UIView *parent, BOOL visible, UIView **glyph, UIView **disc) {
    for (UIView *v in parent.subviews) {
        if (SGRIsGlassShape(v)) continue;
        if (v.layer.backgroundColor && CGColorGetAlpha(v.layer.backgroundColor) > 0) {
            v.backgroundColor = UIColor.clearColor;
            v.opaque = NO;
        }
        BOOL shown = visible && !v.hidden && v.alpha > 0;
        if (shown && !CGRectIsEmpty(v.bounds)) {
            if (!*glyph && ([v isKindOfClass:UIImageView.class] || [v isKindOfClass:NSClassFromString(@"SPTEncoreIconView")]))
                *glyph = v;
            if (!*disc && v.layer.cornerRadius > 0 && fabs(v.bounds.size.width - v.bounds.size.height) <= 1)
                *disc = v;
        }
        scanBackButton(v, shown, glyph, disc);
    }
}

void SGRGlassBackButton(UIView *button) {
    if (!button.window || CGRectIsEmpty(button.bounds)) return;
    button.backgroundColor = UIColor.clearColor;
    button.opaque = NO;
    button.clipsToBounds = NO;
    UIView *glyph = nil, *disc = nil;
    scanBackButton(button, YES, &glyph, &disc);
    UIView *anchor = glyph ?: disc ?: button;
    CGPoint middle = CGPointMake(CGRectGetMidX(anchor.bounds), CGRectGetMidY(anchor.bounds));
    SGRGlassInsideAt(button, &kCapsule, SGRGlassCircleSize, [anchor convertPoint:middle toView:button]);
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
