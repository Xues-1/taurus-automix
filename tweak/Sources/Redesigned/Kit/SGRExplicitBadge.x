// The two component identifiers and the two RetrievalRowKit classes occur in all three supported IPAs.
#import "Core/SGCore.h"
#import "Shared/Player/NowPlayingExtras.h"
#import "SGRAccent.h"
#import "SGRTokens.h"

@interface SGRBadgeGroup : NSObject
@property (nonatomic, strong) NSHashTable<UIView *> *sources;
@property (nonatomic, strong) CALayer *overlay;
@property (nonatomic, weak) UIView *shown, *spacingAfter;
@property (nonatomic, weak) NSLayoutConstraint *gap;
@property (nonatomic) CGFloat originalSpacing, appliedSpacing;
@property (nonatomic) SGRExplicitBadgeStyle style;
@property (nonatomic) CGFloat side, scale;
@property (nonatomic, strong) UIColor *ink;
@end
@implementation SGRBadgeGroup
@end

@interface SGRBadgeState : NSObject
@property (nonatomic, strong) CALayer *originalMask, *emptyMask;
@property (nonatomic, weak) UIView *groupView;
@end
@implementation SGRBadgeState
@end

static NSHashTable<UIView *> *badges;
static char stateKey, groupKey;
static BOOL applyingMask;
static SGRExplicitBadgeStyle style;
static Class retrievalExplicit, retrieval19;
static void installBadgeHooks(void);

static BOOL explicitBadge(UIView *view) {
    NSString *identifier = view.accessibilityIdentifier;
    return [identifier isEqualToString:@"Components.UI.ExplicitIcon"] || [identifier isEqualToString:@"Components.UI.19andOverIcon"]
        || (retrievalExplicit && [view isKindOfClass:retrievalExplicit]) || (retrieval19 && [view isKindOfClass:retrieval19]);
}

// Spotify can put the icons side by side or give each a holder in the same badge stack.
static UIView *groupViewFor(UIView *source) {
    UIView *parent = source.superview;
    UIStackView *stack = (id)parent.superview;
    if ([stack isKindOfClass:UIStackView.class] && parent.subviews.count == 1 && [stack.arrangedSubviews containsObject:parent]) return stack;
    return parent;
}

static BOOL shownInGroup(UIView *source, UIView *groupView) {
    if (CGRectIsEmpty(source.bounds)) return NO;
    for (UIView *v = source; v != groupView; v = v.superview)
        if (!v || v.hidden || v.alpha <= 0.01) return NO;
    return YES;
}

// A transparent icon still occupies its slot. With wrapped icons, the holder owns that slot.
static UIView *slotInGroup(UIView *source, UIView *group) {
    UIView *slot = source;
    while (slot && slot.superview != group) slot = slot.superview;
    return slot;
}

// Overlap adjacent badge slots horizontally. Both originals keep their size, visibility and
// accessibility. Only the space joining them changes, so the rest of the row lays out normally.
static void compactPair(UIView *parent, SGRBadgeGroup *group, UIView *first, UIView *second) {
    UIStackView *stack = [parent isKindOfClass:UIStackView.class] ? (id)parent : nil;
    UIView *after = nil;
    NSLayoutConstraint *gap = nil;
    CGFloat overlap = 0;
    first = slotInGroup(first, parent);
    second = slotInGroup(second, parent);
    if (first && second && first != second) {
        if (stack && stack.axis == UILayoutConstraintAxisHorizontal) {
            NSArray *arranged = stack.arrangedSubviews;
            NSUInteger a = [arranged indexOfObjectIdenticalTo:first], b = [arranged indexOfObjectIdenticalTo:second];
            if (a != NSNotFound && b != NSNotFound) {
                if (a > b) { UIView *swap = first; first = second; second = swap; }
                BOOL adjacent = YES;
                for (NSUInteger i = MIN(a,b) + 1; i < MAX(a,b); ++i)
                    if (!((UIView *)arranged[i]).hidden) adjacent = NO;
                if (adjacent) {
                    after = first;
                    overlap = -CGRectGetWidth(second.bounds);
                }
            }
        } else if (!stack) {
            // Encore stacks can express this same gap as a direct leading/trailing constraint.
            for (NSLayoutConstraint *c in parent.constraints) {
                if (!c.active || c.relation != NSLayoutRelationEqual || c.multiplier != 1 ||
                    !((c.firstItem == first && c.secondItem == second) || (c.firstItem == second && c.secondItem == first))) continue;
                if (c.firstAttribute == NSLayoutAttributeLeading && c.secondAttribute == NSLayoutAttributeTrailing) {
                    gap = c;
                    overlap = -CGRectGetWidth(((UIView *)c.firstItem).bounds);
                    break;
                }
                if (c.firstAttribute == NSLayoutAttributeTrailing && c.secondAttribute == NSLayoutAttributeLeading) {
                    gap = c;
                    overlap = CGRectGetWidth(((UIView *)c.secondItem).bounds);
                    break;
                }
            }
        }
    }
    if (after != group.spacingAfter || gap != group.gap) {
        UIView *old = group.spacingAfter;
        if (old && [stack.arrangedSubviews containsObject:old] && [stack customSpacingAfterView:old] == group.appliedSpacing)
            [stack setCustomSpacing:group.originalSpacing afterView:old];
        if (group.gap && group.gap.constant == group.appliedSpacing) group.gap.constant = group.originalSpacing;
        group.spacingAfter = after;
        group.gap = gap;
        group.originalSpacing = after ? [stack customSpacingAfterView:after] : gap.constant;
    }
    if (!after && !gap) return;
    CGFloat current = after ? [stack customSpacingAfterView:after] : gap.constant;
    if (current != group.appliedSpacing) group.originalSpacing = current;
    group.appliedSpacing = overlap;
    if (current == overlap) return;
    if (after) [stack setCustomSpacing:overlap afterView:after];
    else gap.constant = overlap;
}

// Exactly one sibling layer paints for the group. The source keeps its mask, geometry and accessibility.
static void drawGroup(UIView *groupView) {
    SGRBadgeGroup *group = objc_getAssociatedObject(groupView, &groupKey);
    if (!group) return;
    UIView *source = group.shown;
    if (!source || !shownInGroup(source, groupView)) {
        source = nil;
        for (UIView *candidate in group.sources) {
            if (shownInGroup(candidate, groupView)) { source = candidate; break; }
        }
    }
    group.shown = source;
    UIView *other = nil;
    if (source && group.sources.count > 1 && (style == SGRExplicitBadgeE || style == SGRExplicitBadge19)) {
        UIView *sourceSlot = slotInGroup(source, groupView);
        for (UIView *candidate in group.sources) {
            UIView *slot = slotInGroup(candidate, groupView);
            if (slot != sourceSlot && !slot.hidden && CGRectGetWidth(slot.bounds) > 0) { other = candidate; break; }
        }
    }
    compactPair(groupView, group, source, other);
    if (!source) {
        [group.overlay removeFromSuperlayer];
        if (!group.sources.count) objc_setAssociatedObject(groupView, &groupKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    CALayer *layer = group.overlay;
    CGFloat side = MIN(source.bounds.size.width, source.bounds.size.height);
    CGFloat scale = source.window.screen.scale ?: UIScreen.mainScreen.scale;
    UIColor *ink = SGRSecondary();
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (group.style != style || group.side != side || group.scale != scale || ![ink isEqual:group.ink]) {
        UIImage *glyph = SGRExplicitBadgeImage(style, side, ink);
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
        format.scale = scale;
        CGSize size = CGSizeMake(side, side);
        UIImage *bitmap = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:format] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [glyph drawInRect:(CGRect){CGPointZero, size}];
        }];
        layer.contentsScale = scale;
        layer.contents = (__bridge id)bitmap.CGImage;
        group.style = style;
        group.side = side;
        group.scale = scale;
        group.ink = ink;
    }
    CALayer *original = source.layer;
    if (layer.superlayer != original.superlayer) [original.superlayer insertSublayer:layer above:original];
    layer.bounds = original.bounds;
    layer.position = original.position;
    layer.anchorPoint = original.anchorPoint;
    layer.transform = original.transform;
    layer.zPosition = original.zPosition;
    layer.opacity = original.opacity;
    [CATransaction commit];
}

static void joinGroup(UIView *source, SGRBadgeState *state, UIView *next) {
    UIView *old = state.groupView;
    if (old != next) {
        SGRBadgeGroup *group = objc_getAssociatedObject(old, &groupKey);
        [group.sources removeObject:source];
        if (group.shown == source) group.shown = nil;
        drawGroup(old);
        state.groupView = next;
        if (next) {
            group = objc_getAssociatedObject(next, &groupKey);
            if (!group) {
                group = [SGRBadgeGroup new];
                group.sources = [NSHashTable weakObjectsHashTable];
                group.overlay = [CALayer layer];
                group.overlay.contentsGravity = kCAGravityResizeAspect;
                objc_setAssociatedObject(next, &groupKey, group, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            [group.sources addObject:source];
        }
    }
    drawGroup(next);
}

static void applyBadge(UIView *view) {
    SGRBadgeState *state = objc_getAssociatedObject(view, &stateKey);
    if (style == SGRExplicitBadgeSpotify || !explicitBadge(view)) {
        if (!state) return;
        joinGroup(view, state, nil);
        applyingMask = YES;
        view.layer.mask = state.originalMask;
        applyingMask = NO;
        [badges removeObject:view];
        objc_setAssociatedObject(view, &stateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (!state) {
        state = [SGRBadgeState new];
        state.originalMask = view.layer.mask;
        state.emptyMask = [CALayer layer];
        objc_setAssociatedObject(view, &stateKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!badges) badges = [NSHashTable weakObjectsHashTable];
        [badges addObject:view];
    }
    if (view.layer.mask != state.emptyMask) {
        applyingMask = YES;
        view.layer.mask = state.emptyMask;
        applyingMask = NO;
    }
    joinGroup(view, state, style == SGRExplicitBadgeHidden ? nil : groupViewFor(view));
}

void SGRRefreshExplicitBadges(void) {
    if (!SGRedesignedUI()) return;
    SGRExplicitBadgeStyle next = SGRExplicitBadgeStyleNow();
    if (next == style) return;
    BOOL discover = style == SGRExplicitBadgeSpotify;
    style = next;
    SGNowPlayingSetHideExplicit(style == SGRExplicitBadgeHidden);
    for (UIView *view in badges.allObjects) applyBadge(view);
    if (discover) {
        installBadgeHooks();
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
            if ([scene isKindOfClass:UIWindowScene.class])
                for (UIWindow *window in ((UIWindowScene *)scene).windows) SGForEachView(window, ^(UIView *view) { applyBadge(view); });
    }
    [NSNotificationCenter.defaultCenter postNotificationName:SGRExplicitBadgeDidChangeNotification object:nil];
}

// A stack moves its holders during layout; a hidden/alpha change can also select the other badge before any layout.
static void updateDrawing(UIView *view) {
    SGRBadgeState *state = objc_getAssociatedObject(view, &stateKey);
    drawGroup(state.groupView);
    drawGroup(view);
    if (!state) drawGroup(view.superview);
}

%hook UIView
- (void)didMoveToWindow {
    %orig;
    if (style && self.window) applyBadge(self);
}
- (void)didMoveToSuperview {
    %orig;
    if (style) applyBadge(self);
}
- (void)layoutSubviews {
    %orig;
    if (style) {
        applyBadge(self);
        drawGroup(self);
    }
}
- (void)setAccessibilityIdentifier:(NSString *)identifier {
    %orig;
    if (style) applyBadge(self);
}
- (void)setHidden:(BOOL)hidden {
    %orig;
    if (style == SGRExplicitBadgeE || style == SGRExplicitBadge19) updateDrawing(self);
}
- (void)setAlpha:(CGFloat)alpha {
    %orig;
    if (style == SGRExplicitBadgeE || style == SGRExplicitBadge19) updateDrawing(self);
}
%end

%hook CALayer
- (void)setMask:(CALayer *)mask {
    if (NSThread.isMainThread && style && !applyingMask) {
        id delegate = self.delegate;
        SGRBadgeState *state = objc_getAssociatedObject(delegate, &stateKey);
        if (state && ((UIView *)delegate).layer == self) {
            if (mask != state.emptyMask) state.originalMask = mask;
            return;
        }
    }
    %orig;
}
%end

static void installBadgeHooks(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        retrievalExplicit = SGFileprivateViewClass("_TtCCC36CreativeWorkPlatform_RetrievalRowKit21RetrievalRowElementUI10BadgesViewP33_9D5FF3EB21C9757CC8B47C2445B48C7B13ExplicitBadge", UIView.class);
        retrieval19 = SGFileprivateViewClass("_TtCCC36CreativeWorkPlatform_RetrievalRowKit21RetrievalRowElementUI10BadgesViewP33_9D5FF3EB21C9757CC8B47C2445B48C7B17NineteenPlusBadge", UIView.class);
        %init;
    });
}

%ctor {
    if (!SGRedesignedUI()) return;
    style = SGRExplicitBadgeStyleNow();
    SGNowPlayingSetHideExplicit(style == SGRExplicitBadgeHidden);
    if (style) installBadgeHooks();
    [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGPrefsChanged(); SGRRefreshExplicitBadges(); });
    }];
}
