#import "SGGlass.h"
#import "SGRuntime.h"
#import "SGUIMode.h"

static SGGlassChoices policy = {.interactive = YES};
static BOOL reduceTransparency;
static NSHashTable<UIView<SGAdaptiveGlass> *> *adaptivePanes;
static char kProminent;

static void applyTransparency(UIView<SGAdaptiveGlass> *pane) {
    BOOL prominent = [objc_getAssociatedObject(pane, &kProminent) boolValue];
    [pane setSolidFill:reduceTransparency ? [UIColor colorWithWhite:prominent ? 0.26 : 0.16 alpha:1] : nil];
    SGGlassSyncTouch(pane);
}

void SGSetLegacyGlassProminent(UIView *pane, BOOL prominent) {
    if ([objc_getAssociatedObject(pane, &kProminent) boolValue] == prominent) return;
    objc_setAssociatedObject(pane, &kProminent, @(prominent), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (reduceTransparency) applyTransparency((UIView<SGAdaptiveGlass> *)pane);
}

void SGInstallGlassChoices(SGGlassChoices choices) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        policy = choices;
        if (!choices.legacy) return;
        reduceTransparency = choices.reduceTransparency;
        adaptivePanes = [NSHashTable weakObjectsHashTable];
        [NSNotificationCenter.defaultCenter addObserverForName:UIAccessibilityReduceTransparencyStatusDidChangeNotification
            object:nil queue:nil usingBlock:^(NSNotification *note) {
                dispatch_block_t refresh = ^{
                    reduceTransparency = UIAccessibilityIsReduceTransparencyEnabled();
                    for (UIView<SGAdaptiveGlass> *pane in adaptivePanes.allObjects) applyTransparency(pane);
                };
                if (NSThread.isMainThread) refresh(); else dispatch_async(dispatch_get_main_queue(), refresh);
            }];
    });
}

SGPaneKind SGGlassPaneKind(void) {
    if (!policy.legacy) return SGPaneSystem;
    return SGLegacyGlassAvailable() ? SGPaneLegacy : SGPaneBlur;
}

@interface SGLegacyBlurPane : UIVisualEffectView <SGAdaptiveGlass>
@end
@implementation SGLegacyBlurPane
- (void)setSolidFill:(UIColor *)fill {
    self.contentView.hidden = fill != nil;
    self.backgroundColor = fill;
    if (fill) self.effect = nil;
    else if (!self.effect) self.effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
}
@end

UIView *SGNewLegacyPane(void) {
    SGLegacyGlassView *pane = [[SGLegacyGlassView alloc] initWithFrame:CGRectZero];
    if (pane) {
        pane.clear = policy.clear;
        pane.contentView.backgroundColor = [UIColor colorWithWhite:policy.tintWhite alpha:policy.tintAlpha];
    }
    UIView<SGAdaptiveGlass> *surface = pane;
    if (!surface) surface = [SGLegacyBlurPane new];
    surface.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [adaptivePanes addObject:surface];
    applyTransparency(surface);
    return surface;
}

BOOL SGGlassTouchEnabled(UIView *pane) {
    return policy.interactive && !reduceTransparency && [pane isKindOfClass:SGLegacyGlassView.class] && SGLegacyGlassAvailable();
}

// +effectWithStyle: is the only initializer UIGlassEffect has; a bare -init leaves the material
// unresolved and the pane renders as a plain blur, while the capsule shape, which is the view's
// own property, still comes out right. Spotify's own Reprise glass builds its effect the same way.
UIVisualEffect *SGGlassEffect(void) {
    Class glass = SGBelowiOS26() ? Nil : NSClassFromString(@"UIGlassEffect");
    if ([glass respondsToSelector:@selector(effectWithStyle:)]) return [glass effectWithStyle:0];
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
}

static char kKind;

static UIView *newPane(SGPaneKind kind) {
    UIView *glass;
    if (kind == SGPaneSystem) glass = [[UIVisualEffectView alloc] initWithEffect:SGGlassEffect()];
    else glass = SGNewLegacyPane();
    objc_setAssociatedObject(glass, &kKind, @(kind), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    glass.userInteractionEnabled = NO;
    // A pane goes in at index 0, but a host that rebuilds its content puts that in at index 0 too
    // and the pane would end up over it. Depth keeps a pane behind whatever the host draws.
    glass.layer.zPosition = -1;
    return glass;
}

UIView *SGGlassFor(UIView *host, const void *key) {
    UIView *glass = objc_getAssociatedObject(host, key);
    SGPaneKind kind = SGGlassPaneKind();
    if (!glass || [objc_getAssociatedObject(glass, &kKind) integerValue] != kind) {
        [glass removeFromSuperview];
        glass = newPane(kind);
        objc_setAssociatedObject(host, key, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (glass.superview != host) [host insertSubview:glass atIndex:0];
    return glass;
}

static char kPanesKey;

UIView *SGGlassAt(UIView *host, NSUInteger index) {
    NSMutableArray<UIView *> *panes = objc_getAssociatedObject(host, &kPanesKey);
    if (!panes) {
        panes = [NSMutableArray array];
        objc_setAssociatedObject(host, &kPanesKey, panes, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    SGPaneKind kind = SGGlassPaneKind();
    while (panes.count <= index) [panes addObject:newPane(kind)];
    UIView *glass = panes[index];
    if ([objc_getAssociatedObject(glass, &kKind) integerValue] != kind) {
        [glass removeFromSuperview];
        panes[index] = glass = newPane(kind);
    }
    glass.hidden = NO;
    if (glass.superview != host) [host insertSubview:glass atIndex:0];
    return glass;
}

void SGHideGlassFrom(UIView *host, NSUInteger count) {
    NSArray<UIView *> *panes = objc_getAssociatedObject(host, &kPanesKey);
    for (NSUInteger i = count; i < panes.count; i++) panes[i].hidden = YES;
}

@interface SGGlassShape : NSObject {
@public
    BOOL capsule;
    CGFloat radius;
}
@end
@implementation SGGlassShape
@end

static char kNativeShape;

void SGShapeGlass(UIView *glass, CGFloat radius, BOOL capsule) {
    if (!glass) return;
    if ([glass isKindOfClass:SGLegacyGlassView.class]) {
        SGLegacyGlassView *legacy = (SGLegacyGlassView *)glass;
        legacy.capsule = capsule;
        legacy.cornerRadius = radius;
        return;
    }
    static Class configClass, cornerRadiusClass;
    static BOOL canCapsule, canUniform;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        configClass = NSClassFromString(@"UICornerConfiguration");
        cornerRadiusClass = NSClassFromString(@"UICornerRadius");
        canCapsule = [configClass respondsToSelector:@selector(capsuleConfiguration)];
        canUniform = [configClass respondsToSelector:@selector(configurationWithUniformRadius:)]
            && [cornerRadiusClass respondsToSelector:@selector(fixedRadius:)];
    });
    BOOL wantCapsule = capsule && canCapsule;
    SGGlassShape *cached = objc_getAssociatedObject(glass, &kNativeShape);
    if (cached && cached->capsule == wantCapsule && (wantCapsule || cached->radius == radius)) return;

    id shape = nil;
    if (configClass && [glass respondsToSelector:@selector(setCornerConfiguration:)]) {
        if (wantCapsule) {
            shape = [configClass capsuleConfiguration];
        } else if (canUniform) {
            shape = [configClass configurationWithUniformRadius:[cornerRadiusClass fixedRadius:radius]];
        }
    }
    if (shape) {
        [glass setCornerConfiguration:shape];
        glass.clipsToBounds = NO;
        if (!cached) {
            cached = [SGGlassShape new];
            objc_setAssociatedObject(glass, &kNativeShape, cached, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        cached->capsule = wantCapsule;
        cached->radius = radius;
    } else {
        if (cached) objc_setAssociatedObject(glass, &kNativeShape, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        glass.layer.cornerRadius = capsule ? glass.bounds.size.height / 2 : radius;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        glass.clipsToBounds = YES;
    }
}

void SGPresentDark(UIViewController *controller) {
    controller.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    controller.presentationController.overrideTraitCollection = [UITraitCollection traitCollectionWithUserInterfaceStyle:UIUserInterfaceStyleDark];
}
