#import "Core/SGCore.h"
#import "SGRGlass.h"
#import "SGRHeldAlpha.h"
#import "SGRTokens.h"
#import <objc/message.h>

typedef NS_ENUM(NSInteger, SGRGlassMode) {
    SGRGlassModeGlass,
    SGRGlassModeBlur,
    SGRGlassModeSolid,
    SGRGlassModeLegacy,
    SGRGlassModeLegacyBlur,
};

static SGRGlassMode glassMode(void) {
    SGPaneKind kind = SGGlassPaneKind();
    if (kind != SGPaneSystem) return kind == SGPaneLegacy ? SGRGlassModeLegacy : SGRGlassModeLegacyBlur;
    if (SGRReduceTransparency()) return SGRGlassModeSolid;
    if (!SGBelowiOS26()) return SGRGlassModeGlass;
    return SGRGlassModeBlur;
}

#pragma mark - the listener's glass

// Light and Dark, laid in the glass as its tint: a shade, so what is behind it still comes through.
static const CGFloat kLightTintAlpha = 0.3, kDarkTintAlpha = 0.45;

SGRGlassMaterial SGRStoredGlassMaterial(void) {
    return SGInt(SGRKeyGlassMaterial, SGRGlassMaterialRegular) == SGRGlassMaterialClear ? SGRGlassMaterialClear : SGRGlassMaterialRegular;
}

SGRGlassTint SGRStoredGlassTint(void) {
    NSInteger tint = SGInt(SGRKeyGlassTint, SGRGlassTintNone);
    return tint == SGRGlassTintLight || tint == SGRGlassTintDark ? tint : SGRGlassTintNone;
}

// The choices the launch started with, read as the redesign starts rather than when the first glass is made: a launch
// under Reduce Transparency makes no glass until it is switched off, and choices changed in between wait for a restart.
static SGRGlassMaterial sg_material;
static SGRGlassTint sg_tint;
static BOOL sg_interactive;

__attribute__((constructor)) static void readGlassChoices(void) {
    if (!SGRedesignedUI()) return;
    sg_material = SGRStoredGlassMaterial();
    sg_tint = SGRStoredGlassTint();
    sg_interactive = SGEnabled(SGRKeyGlassInteractive);
    SGInstallGlassChoices((SGGlassChoices){
        .legacy = SGBelowiOS26() && SGFlag(SGKeyLegacyGlass, NO),
        .clear = sg_material == SGRGlassMaterialClear, .interactive = sg_interactive,
        .reduceTransparency = SGRReduceTransparency(), .tintWhite = sg_tint == SGRGlassTintLight,
        .tintAlpha = sg_tint == SGRGlassTintDark ? kDarkTintAlpha : sg_tint == SGRGlassTintLight ? kLightTintAlpha : 0,
    });
}

UIVisualEffect *SGRGlassEffect(void) {
    if (@available(iOS 26.0, *)) {
        UIGlassEffect *effect = [UIGlassEffect effectWithStyle:sg_material == SGRGlassMaterialClear ? UIGlassEffectStyleClear : UIGlassEffectStyleRegular];
        if (sg_tint == SGRGlassTintLight) effect.tintColor = [UIColor colorWithWhite:1 alpha:kLightTintAlpha];
        if (sg_tint == SGRGlassTintDark) effect.tintColor = [UIColor colorWithWhite:0 alpha:kDarkTintAlpha];
        effect.interactive = sg_interactive;
        return effect;
    }
    return SGGlassEffect();
}

static char kRestyledKey;

// UIKit's own glass behind its tab bar's tabs is Regular, untinted and interactive, the choices' defaults, and any effect
// handed to it comes out with its smoothness 0 where UIKit's is 6 (iOS 26.5 simulator, -[UIView _background]), so it is
// left as UIKit made it unless the listener chose otherwise. Set once per view: -[UIView _glassEffect] reads the style
// back as Regular whatever was set, so it cannot tell whether the glass is still the one given, and UIKit kept it
// through selections, resizes and the bar minimizing and expanding (iOS 26.5 simulator, harness/tabbar glass-check.py).
void SGRGlassRestyle(UIView *view) {
    if (@available(iOS 26.0, *)) {
        if (sg_material == SGRGlassMaterialRegular && sg_tint == SGRGlassTintNone && sg_interactive) return;
        if (objc_getAssociatedObject(view, &kRestyledKey)) return;
        SEL get = NSSelectorFromString(@"_glassEffect"), set = NSSelectorFromString(@"_setGlassEffect:");
        if (![view respondsToSelector:get] || ![view respondsToSelector:set]) return;
        if (![((id (*)(id, SEL))objc_msgSend)(view, get) isKindOfClass:UIGlassEffect.class]) return;
        ((void (*)(id, SEL, id))objc_msgSend)(view, set, SGRGlassEffect());
        objc_setAssociatedObject(view, &kRestyledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// A shape takes no touch: the control it backs does. Interactive glass gives under the touches of the view UIKit
// asks -_flexInteractionGestureView for when a finger comes down, the glass itself unless that view names another,
// as UIKit's own glass background behind a button names the button. So the shape names its control, the one
// SGRGlassBacks gave it or else the control it sits in: the glass answers the control's touches while the control
// keeps them, with its action, highlight and accessibility. A disabled control names nothing, so its glass stays
// still as UIKit's does. Should UIKit stop asking, the glass stays still and the control works as ever (the
// simulator, iOS 26.5: a shape that took touches itself left its button without a tap).
@interface SGRGlassShape : UIVisualEffectView
@property (nonatomic, weak) UIControl *backedControl;
@end

@implementation SGRGlassShape
- (UIView *)_flexInteractionGestureView {
    UIView *control = self.backedControl ?: self.superview;
    if (!control || ([control isKindOfClass:UIControl.class] && !((UIControl *)control).isEnabled)) return self;
    return control;
}
@end

void SGRGlassBacks(UIView *shape, UIControl *control) {
    if ([shape isKindOfClass:SGRGlassShape.class]) ((SGRGlassShape *)shape).backedControl = control;
    else if ([shape isKindOfClass:SGLegacyGlassView.class]) SGGlassInteractiveVia(control, shape.superview, shape);
}

static UIVisualEffect *shapeEffect(SGRGlassMode mode) {
    return mode == SGRGlassModeBlur ? [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark] : SGRGlassEffect();
}

static UIView *newShape(SGRGlassMode mode) {
    UIView *shape;
    switch (mode) {
        case SGRGlassModeLegacy:
        case SGRGlassModeLegacyBlur:
            shape = SGNewLegacyPane();
            break;
        case SGRGlassModeGlass:
            shape = [[SGRGlassShape alloc] initWithEffect:shapeEffect(mode)];
            break;
        case SGRGlassModeBlur:
            shape = [[UIVisualEffectView alloc] initWithEffect:shapeEffect(mode)];
            break;
        case SGRGlassModeSolid:
            shape = [UIView new];
            shape.backgroundColor = SGRSolidGlassFill();
            break;
    }
    shape.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    shape.userInteractionEnabled = NO;
    return shape;
}

#pragma mark - inside a control

static char kInsideModeKey, kFilmKey;

BOOL SGRIsGlassShape(UIView *view) {
    return SGIsGlassSurface(view) || objc_getAssociatedObject(view, &kInsideModeKey) != nil;
}

// The film that makes a shape prominent, inside the effect's own content view so the corners clip it.
static void keepFilm(UIView *shape, BOOL prominent, SGRGlassMode mode) {
    if (mode == SGRGlassModeSolid) {
        shape.backgroundColor = prominent ? [SGRSolidGlassFill() colorWithAlphaComponent:0.26] : SGRSolidGlassFill();
        return;
    }
    if (mode == SGRGlassModeLegacy || mode == SGRGlassModeLegacyBlur) SGSetLegacyGlassProminent(shape, prominent);
    UIView *film = objc_getAssociatedObject(shape, &kFilmKey);
    if (!prominent) {
        film.hidden = YES;
        return;
    }
    UIView *content = [shape isKindOfClass:UIVisualEffectView.class] ? ((UIVisualEffectView *)shape).contentView : shape;
    if ([shape isKindOfClass:SGLegacyGlassView.class]) content = ((SGLegacyGlassView *)shape).contentView;
    if (!film) {
        film = [UIView new];
        film.backgroundColor = mode == SGRGlassModeLegacy ? SGRSolidGlassFill() : [UIColor colorWithWhite:1 alpha:0.14];
        film.userInteractionEnabled = NO;
        film.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        objc_setAssociatedObject(shape, &kFilmKey, film, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    film.hidden = NO;
    if (film.superview != content) [content addSubview:film];
    // The effect's content view does not clip, so the film carries the shape's corners itself; square ones
    // drew a lighter rectangle around the playlist's Play capsule (harness, 2026-09-17).
    if (!CGRectEqualToRect(film.frame, content.bounds)) {
        film.frame = content.bounds;
        film.layer.cornerRadius = MIN(content.bounds.size.width, content.bounds.size.height) / 2;
        film.layer.cornerCurve = kCACornerCurveContinuous;
    }
}

UIView *SGRGlassCapsuleInside(UIView *control, const void *key, CGSize size, BOOL prominent) {
    if (!control || !key) return nil;
    SGRGlassMode mode = glassMode();
    UIView *shape = objc_getAssociatedObject(control, key);
    if (shape && [objc_getAssociatedObject(shape, &kInsideModeKey) integerValue] != mode) {
        [shape removeFromSuperview];
        shape = nil;
    }
    if (!shape) {
        shape = newShape(mode);
        shape.accessibilityElementsHidden = YES;
        shape.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin
                               | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        objc_setAssociatedObject(shape, &kInsideModeKey, @(mode), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(control, key, shape, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (shape.superview != control) [control addSubview:shape];
    // First among the control's subviews, so the glyph the control draws is genuinely after the shape in the
    // tree. The shape used to be added last and pushed back with zPosition -1 instead, which sorts the
    // compositing but not what glass takes for its backdrop: on the phone the glyph above it was captured
    // into it, so the button showed a soft ghost of its icon through the glass and no icon over it
    // (issue #39, iOS 26.1). The simulator's glass does not refract and shows neither order failing, so this
    // one is ordered the plain way rather than by depth. Re-asserted on every pass the caller makes, since a
    // control that rebuilds its content puts that in at index 0 too and would end up under the shape.
    if (control.subviews.firstObject != shape) [control insertSubview:shape atIndex:0];
    shape.hidden = size.width <= 0 || size.height <= 0;
    CGRect bounds = CGRectMake(0, 0, size.width, size.height);
    if (!CGRectEqualToRect(shape.bounds, bounds)) {
        shape.bounds = bounds;
        SGShapeGlass(shape, MIN(size.width, size.height) / 2, YES);
    }
    keepFilm(shape, prominent, mode);
    if (mode == SGRGlassModeLegacy) SGGlassInteractive(control, shape);
    CGPoint middle = CGPointMake(CGRectGetMidX(control.bounds), CGRectGetMidY(control.bounds));
    if (!CGPointEqualToPoint(shape.center, middle)) shape.center = middle;
    return shape;
}

UIView *SGRGlassInsideAt(UIView *control, const void *key, CGFloat side, CGPoint center) {
    UIView *shape = SGRGlassCapsuleInside(control, key, CGSizeMake(side, side), NO);
    if (shape && !CGPointEqualToPoint(shape.center, center)) shape.center = center;
    return shape;
}

UIView *SGRGlassInside(UIView *control, const void *key, CGFloat side) {
    return SGRGlassCapsuleInside(control, key, CGSizeMake(side, side), NO);
}

#pragma mark - a group of controls on one capsule

// How far apart two controls may stand and still share a group's capsule.
static const CGFloat kGroupGap = 16;
// The fade and the capsule's return out of the control whose menu ended.
static const NSTimeInterval kGroupReturn = 0.25;
static char kGroupKey, kOpenGroupKey;

// The controls one capsule backs. While a menu opened from one of them is up: its source, and the alphas the others
// come back at. The source is held until its menu ends, so the group is never left waiting on a source that is gone.
@interface SGRGlassGroup : NSObject
@property (nonatomic, weak) UIView *holder, *pane;
@property (nonatomic, strong) UIView *source;
@property (nonatomic, strong) NSHashTable<UIView *> *controls;
@property (nonatomic, strong) NSMapTable<UIView *, NSNumber *> *peerAlphas;
@property (nonatomic) void (*holdPeer)(UIView *, BOOL);
@end

@implementation SGRGlassGroup
@end

static SGRGlassGroup *groupHolding(UIView *view) {
    for (UIView *v = view; v; v = v.superview) {
        SGRGlassGroup *group = objc_getAssociatedObject(v, &kGroupKey);
        if ([group.controls containsObject:v]) return group;
    }
    return nil;
}

UIView *SGRGlassGroupPillInside(UIView *holder, NSArray<UIView *> *controls, const void *key, CGSize size) {
    if (!holder || !key) return nil;
    SGRGlassGroup *group = objc_getAssociatedObject(holder, &kGroupKey);
    if (group.source) return group.pane;
    if (!group) {
        group = [SGRGlassGroup new];
        group.holder = holder;
        group.controls = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(holder, &kGroupKey, group, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    for (UIView *control in group.controls.allObjects) {
        if (![controls containsObject:control] && objc_getAssociatedObject(control, &kGroupKey) == group)
            objc_setAssociatedObject(control, &kGroupKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [group.controls removeAllObjects];
    holder.hidden = !controls.count;
    if (!controls.count) {
        SGGlassDetachTouch(group.pane);
        return nil;
    }
    UIView *pane = SGRGlassCapsuleInside(holder, key, size, NO);
    group.pane = pane;
    for (UIView *control in controls) {
        [group.controls addObject:control];
        objc_setAssociatedObject(control, &kGroupKey, group, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return pane;
}

UIView *SGRGlassGroupPill(UIView *host, NSArray<UIView *> *controls, const void *key, CGFloat height, CGFloat pad) {
    if (!host || !key) return nil;
    UIView *holder = objc_getAssociatedObject(host, key);
    SGRGlassGroup *group = objc_getAssociatedObject(holder, &kGroupKey);
    if (group.source) return group.pane;
    if (!holder && !controls.count) return nil;
    if (!holder) {
        holder = [UIView new];
        holder.userInteractionEnabled = NO;
        objc_setAssociatedObject(host, key, holder, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // Trailing first; the capsule takes the run that stands side by side from the trailing control, so one parked
    // apart (a button Spotify shows later stands at the row's leading edge until it is placed) does not stretch it.
    NSMutableArray<UIView *> *visible = [NSMutableArray array];
    for (UIView *control in controls) {
        if (SGRGlassGroupPeerHasSlot(control)) [visible addObject:control];
    }
    [visible sortUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGFloat ax = CGRectGetMaxX(SGFrameIn(a, host)), bx = CGRectGetMaxX(SGFrameIn(b, host));
        return ax > bx ? NSOrderedAscending : ax < bx ? NSOrderedDescending : NSOrderedSame;
    }];
    CGFloat minX = CGFLOAT_MAX, maxX = -CGFLOAT_MAX, midY = 0;
    NSMutableArray<UIView *> *grouped = [NSMutableArray array];
    for (UIView *control in visible) {
        CGRect span = SGFrameIn(control, host);
        if (grouped.count && minX - CGRectGetMaxX(span) > kGroupGap) break;
        minX = MIN(minX, CGRectGetMinX(span));
        maxX = MAX(maxX, CGRectGetMaxX(span));
        midY += CGRectGetMidY(span);
        [grouped addObject:control];
    }
    if (!grouped.count) return SGRGlassGroupPillInside(holder, @[], key, CGSizeZero);
    midY /= grouped.count;
    if (holder.superview != host) [host insertSubview:holder atIndex:0];
    else if (host.subviews.firstObject != holder) [host sendSubviewToBack:holder];
    CGRect frame = CGRectMake(round(minX - pad), round(midY - height / 2), round(maxX - minX + 2 * pad), height);
    if (!CGRectEqualToRect(holder.frame, frame)) holder.frame = frame;
    UIView *pane = SGRGlassGroupPillInside(holder, grouped, key, frame.size);
    if ([pane isKindOfClass:SGLegacyGlassView.class]) {
        SGRGlassGroup *owner = objc_getAssociatedObject(holder, &kGroupKey);
        SGGlassInteractiveGroup(host, holder, pane, owner.controls);
    }
    return pane;
}

static void openGroup(UIView *source, id<UIContextMenuInteractionAnimating> animator, void (*holdPeer)(UIView *, BOOL)) {
    SGRGlassGroup *group = groupHolding(source);
    UIView *holder = group.holder;
    if (!group.pane || group.source || group.controls.count < 2 || source.window != holder.window) return;
    group.source = source;
    group.holdPeer = holdPeer;
    if (holdPeer) objc_setAssociatedObject(source, &kOpenGroupKey, group, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    group.peerAlphas = [NSMapTable weakToStrongObjectsMapTable];
    // The control the menu comes out of stays: the source itself, or the control a menu's anchor sits in.
    for (UIView *control in group.controls) {
        if (![source isDescendantOfView:control]) {
            [group.peerAlphas setObject:@(control.alpha) forKey:control];
            if (holdPeer) holdPeer(control, YES);
        }
    }
    NSMapTable<UIView *, NSNumber *> *peers = group.peerAlphas;
    // The material stays installed, hidden with its holder, so it samples its backdrop as soon as it is back.
    holder.hidden = YES;
    void (^fade)(void) = ^{
        for (UIView *peer in peers) peer.alpha = 0;
    };
    if (animator) [animator addAnimations:fade];
    else fade();
}

void SGRGlassGroupDropdownOpened(UIView *source, void (*holdPeer)(UIView *, BOOL)) {
    openGroup(source, nil, holdPeer);
}

void SGRGlassGroupMenuOpened(UIView *source, id<UIContextMenuInteractionAnimating> animator) {
    openGroup(source, animator, NULL);
}

BOOL SGRGlassGroupPeerHasSlot(UIView *control) {
    if (CGRectIsEmpty(control.bounds) || control.hidden) return NO;
    if (SGRGlassGroupAlpha(control) > 0.01 || objc_getAssociatedObject(control, SGRHeldAlphaKey())) return YES;
    SGRGlassGroup *group = groupHolding(control);
    return group.holdPeer && [group.peerAlphas objectForKey:control];
}

static void slideBack(CALayer *layer, NSString *keyPath, CGFloat from, CGFloat to, BOOL additive) {
    CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:keyPath];
    animation.fromValue = @(from);
    animation.toValue = @(to);
    animation.additive = additive;
    animation.duration = kGroupReturn;
    animation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [layer addAnimation:animation forKey:[@"SGRGlassGroup." stringByAppendingString:keyPath]];
}

// Restored through a UIView animation rather than the menu's animator: that sets the alphas at once, so they are back
// even when the animator's animations never run (its completion did not come on the phone, ContextMenu.x).
void SGRGlassGroupMenuClosed(UIView *source) {
    SGRGlassGroup *group = objc_getAssociatedObject(source, &kOpenGroupKey) ?: groupHolding(source);
    if (!group.source || group.source != source) return;
    NSMapTable<UIView *, NSNumber *> *peers = group.peerAlphas;
    for (UIView *peer in peers) if (group.holdPeer) group.holdPeer(peer, NO);
    group.holdPeer = NULL;
    objc_setAssociatedObject(source, &kOpenGroupKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    group.source = nil;
    group.peerAlphas = nil;
    UIView *holder = group.holder, *pane = group.pane;
    holder.hidden = NO;
    BOOL slides = source.window && !SGRReduceMotion();
    CGPoint middle = CGPointMake(CGRectGetMidX(source.bounds), CGRectGetMidY(source.bounds));
    if (slides && pane) {
        CGFloat scale = MIN(1, CGRectGetWidth(source.bounds) / MAX(1, CGRectGetWidth(pane.bounds)));
        slideBack(pane.layer, @"transform.scale.x", scale, 1, NO);
        slideBack(pane.layer, @"position.x", [source convertPoint:middle toView:holder].x - pane.center.x, 0, YES);
    }
    [UIView animateWithDuration:kGroupReturn delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut
                     animations:^{
        for (UIView *peer in peers) {
            peer.alpha = [peers objectForKey:peer].doubleValue;
            if (slides && peer.superview)
                slideBack(peer.layer, @"position.x", [source convertPoint:middle toView:peer.superview].x - CGRectGetMidX(peer.frame), 0, YES);
        }
    } completion:nil];
}

void SGRGlassGroupSetAlpha(UIView *control, CGFloat alpha) {
    SGRGlassGroup *group = objc_getAssociatedObject(control, &kGroupKey);
    if (group.source && [group.peerAlphas objectForKey:control]) {
        [group.peerAlphas setObject:@(alpha) forKey:control];
        return;
    }
    if (control.alpha != alpha) control.alpha = alpha;
}

CGFloat SGRGlassGroupAlpha(UIView *control) {
    SGRGlassGroup *group = objc_getAssociatedObject(control, &kGroupKey);
    NSNumber *held = group.source ? [group.peerAlphas objectForKey:control] : nil;
    return held ? held.doubleValue : control.alpha;
}

void SGRShowGlass(UIView *shape, BOOL shown) {
    if ([shape isKindOfClass:UIVisualEffectView.class] && ![shape conformsToProtocol:@protocol(SGAdaptiveGlass)]) {
        UIVisualEffectView *glass = (UIVisualEffectView *)shape;
        if ((glass.effect != nil) != shown)
            glass.effect = shown ? shapeEffect([objc_getAssociatedObject(shape, &kInsideModeKey) integerValue]) : nil;
    } else {
        shape.alpha = shown ? 1 : 0;
    }
}

void SGRRefreshGlass(UIView *shape) {
    if (![shape isKindOfClass:UIVisualEffectView.class] || [shape conformsToProtocol:@protocol(SGAdaptiveGlass)]) return;
    UIVisualEffectView *glass = (UIVisualEffectView *)shape;
    if (!glass.effect || glass.hidden || !glass.window) return;
    [UIView performWithoutAnimation:^{
        glass.effect = nil;
        glass.effect = shapeEffect([objc_getAssociatedObject(shape, &kInsideModeKey) integerValue]);
    }];
}
