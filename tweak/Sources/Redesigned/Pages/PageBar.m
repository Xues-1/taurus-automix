#import "Pages.h"
#import "Redesigned/Kit/SGRGlass.h"
#import <objc/runtime.h>

@interface SGRPageBarPlates : NSObject
@property (nonatomic, strong) NSMutableArray<UIView *> *plates;
@property (nonatomic, strong) NSMapTable<UIView *, CALayer *> *masked;
@property (nonatomic) UIUserInterfaceStyle priorStyle;
@end
@implementation SGRPageBarPlates
@end

static char kBar, kGlass;

static void conceal(SGRPageBarPlates *state, UIView *background) {
    if (!background || [state.masked objectForKey:background]) return;
    if (background.layer.mask) return;
    CALayer *mask = [CALayer layer];
    [state.masked setObject:mask forKey:background];
    background.layer.mask = mask;
}

static void place(SGRPageBarPlates *state, NSUInteger index, UIView *content, UIView *source, CGSize size) {
    if (index == state.plates.count) {
        UIView *holder = [UIView new];
        holder.userInteractionEnabled = NO;
        holder.accessibilityElementsHidden = YES;
        holder.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        [state.plates addObject:holder];
    }
    UIView *holder = state.plates[index];
    if (holder.superview != content || content.subviews[index] != holder)
        [content insertSubview:holder atIndex:index];
    CGRect control = [source convertRect:source.bounds toView:content];
    CGRect frame = CGRectMake(round(CGRectGetMidX(control) - size.width/2),
                              round(CGRectGetMidY(control) - size.height/2), size.width, size.height);
    if (!CGRectEqualToRect(holder.frame, frame)) holder.frame = frame;
    SGRGlassCapsuleInside(holder, &kGlass, size, NO);
}

void SGRLayoutPageBar(UINavigationBar *bar) {
    UINavigationController *nav = nil;
    for (UIResponder *r = bar.nextResponder; r; r = r.nextResponder) {
        if ([r isKindOfClass:UINavigationController.class]) { nav = (id)r; break; }
    }
    SGRPageBarPlates *state = objc_getAssociatedObject(bar, &kBar);
    if (!bar.window || nav.navigationBar != bar || !SGRPageWantsBar(nav.topViewController)) {
        for (UIView *plate in state.plates) [plate removeFromSuperview];
        for (UIView *v in state.masked)
            if (v.layer.mask == [state.masked objectForKey:v]) v.layer.mask = nil;
        if (state) {
            if (bar.overrideUserInterfaceStyle == UIUserInterfaceStyleDark) bar.overrideUserInterfaceStyle = state.priorStyle;
            objc_setAssociatedObject(bar, &kBar, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return;
    }
    if (!state) {
        state = [SGRPageBarPlates new];
        state.priorStyle = bar.overrideUserInterfaceStyle;
        state.plates = [NSMutableArray array];
        state.masked = [NSMapTable weakToStrongObjectsMapTable];
        objc_setAssociatedObject(bar, &kBar, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (bar.overrideUserInterfaceStyle != UIUserInterfaceStyleDark) bar.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    UIView *content = nil, *background = nil;
    for (UIView *sub in bar.subviews) {
        if ([sub isKindOfClass:NSClassFromString(@"_UINavigationBarContentView")]) content = sub;
        else if ([sub isKindOfClass:NSClassFromString(@"_UIBarBackground")]) background = sub;
    }
    NSUInteger used = 0;
    for (UIView *sub in content.subviews) {
        if (sub.hidden || sub.alpha <= 0 || CGRectIsEmpty(sub.bounds)) continue;
        if ([sub isKindOfClass:NSClassFromString(@"_UINavigationBarTitleControl")] && bar.topItem.title.length) {
            CGSize size = CGSizeMake(MIN(sub.bounds.size.width + 24, content.bounds.size.width), 44);
            place(state, used++, content, sub, size);
        } else if ([sub isKindOfClass:NSClassFromString(@"_UIButtonBarButton")]) {
            place(state, used++, content, sub, CGSizeMake(MAX(44, sub.bounds.size.width), 44));
        } else if ([sub isKindOfClass:NSClassFromString(@"_UIButtonBarStackView")]) {
            for (UIView *button in sub.subviews)
                if (!button.hidden && button.alpha > 0 && !CGRectIsEmpty(button.bounds))
                    place(state, used++, content, button, CGSizeMake(MAX(44, button.bounds.size.width), 44));
        }
    }
    while (state.plates.count > used) {
        [state.plates.lastObject removeFromSuperview];
        [state.plates removeLastObject];
    }
    if (!used) {
        for (UIView *v in state.masked)
            if (v.layer.mask == [state.masked objectForKey:v]) v.layer.mask = nil;
        [state.masked removeAllObjects];
        return;
    }
    conceal(state, background);
    for (UIView *sub in nav.viewIfLoaded.subviews) {
        CGRect navigationBand = [bar convertRect:bar.bounds toView:nav.viewIfLoaded];
        if (![sub isMemberOfClass:UIView.class] || CGRectGetMaxY(sub.frame) > CGRectGetMaxY(navigationBand) + 1 ||
            !CGRectIntersectsRect(sub.frame, navigationBand)) continue;
        for (UIView *child in sub.subviews)
            if ([child isKindOfClass:UIVisualEffectView.class]) conceal(state, sub);
    }
}
