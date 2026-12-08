// Glass panes kept behind the host's own content.
#import <UIKit/UIKit.h>
#import "SGLegacyGlass.h"
#import "SGGlassTouch.h"

#define SGKeyLegacyGlass @"spotifyglass.redesign.legacyglass"
typedef struct {
    BOOL legacy, clear, interactive, reduceTransparency;
    CGFloat tintWhite, tintAlpha;
} SGGlassChoices;
void SGInstallGlassChoices(SGGlassChoices choices);
typedef NS_ENUM(NSInteger, SGPaneKind) { SGPaneSystem, SGPaneLegacy, SGPaneBlur };
SGPaneKind SGGlassPaneKind(void);
static inline BOOL SGUseLegacyGlass(void) { return SGGlassPaneKind() == SGPaneLegacy; }
void SGSetLegacyGlassProminent(UIView *pane, BOOL prominent);
UIView *SGNewLegacyPane(void);

static inline BOOL SGIsGlassSurface(UIView *view) {
    return [view isKindOfClass:UIVisualEffectView.class] || [view conformsToProtocol:@protocol(SGAdaptiveGlass)];
}
static inline BOOL SGIsGlassPane(UIView *view) {
    for (; view; view = view.superview) if (SGIsGlassSurface(view)) return YES;
    return NO;
}

// UIGlassEffect made the only way that resolves its material, or a dark chrome blur before iOS 26.
UIVisualEffect *SGGlassEffect(void);
UIView *SGGlassFor(UIView *host, const void *key);
// Several panes on one host, addressed by index; panes past `count` are hidden by SGHideGlassFrom.
UIView *SGGlassAt(UIView *host, NSUInteger index);
void SGHideGlassFrom(UIView *host, NSUInteger count);
// Glass takes its shape from cornerConfiguration on iOS 26; layer.cornerRadius is the fallback.
void SGShapeGlass(UIView *glass, CGFloat radius, BOOL capsule);

// Dark whatever the system is set to, for a controller the mod presents. A sheet's glass is its presentation's,
// which the controller's own override does not reach. Call it after modalPresentationStyle is set.
void SGPresentDark(UIViewController *controller);

// The areas each look keeps transparent are its own: Native/Appearance/Repaint.h and
// Redesigned/Kit/SGRRepaint.h.
