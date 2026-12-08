// Glass panes: one UIVisualEffectView per host, kept behind the host's own content.
#import <UIKit/UIKit.h>

// UIGlassEffect made the only way that resolves its material, or a dark chrome blur before iOS 26.
UIVisualEffect *SGGlassEffect(void);
UIVisualEffectView *SGGlassFor(UIView *host, const void *key);
// Several panes on one host, addressed by index; panes past `count` are hidden by SGHideGlassFrom.
UIVisualEffectView *SGGlassAt(UIView *host, NSUInteger index);
void SGHideGlassFrom(UIView *host, NSUInteger count);
// Glass takes its shape from cornerConfiguration on iOS 26; layer.cornerRadius is the fallback.
void SGShapeGlass(UIView *glass, CGFloat radius, BOOL capsule);

static inline BOOL SGBelowiOS26(void) { return NSClassFromString(@"UIGlassEffect") == Nil; }
static inline BOOL SGUseLegacyGlass(void) { return SGBelowiOS26(); }
static inline BOOL SGIsGlassSurface(UIView *view) { return [view isKindOfClass:UIVisualEffectView.class]; }

