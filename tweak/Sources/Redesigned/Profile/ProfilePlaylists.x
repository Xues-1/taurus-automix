#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRSurface.h"
#import "Redesigned/Pages/Pages.h"

@interface SGRProfileActionGlass : UIView
@property (nonatomic, weak) UIView *fade;
@property CGFloat fadeAlpha;
@property (nonatomic, strong) UIColor *fill;
@end
@implementation SGRProfileActionGlass
- (void)setFade:(UIView *)view {
    if (_fade != view) {
        if (_fade.alpha == 0) _fade.alpha = _fadeAlpha;
        _fade = view;
        _fadeAlpha = view.alpha;
    }
    if (view.alpha != 0) view.alpha = 0;
}
@end

static char glassKey;

static BOOL dressSelection(UIView *view, SGRProfileActionGlass *glass) {
    UIView *host = view.superview;
    CGRect plate = view.frame;
    if (!view.window || CGRectIsEmpty(plate) || plate.size.height > 160 ||
        fabs(plate.size.width - host.bounds.size.width) > 1 ||
        CGRectGetMaxY(plate) < CGRectGetMaxY(host.bounds) - 1 ||
        CGRectGetMinY(plate) > CGRectGetMaxY(host.bounds) ||
        (!glass && !SGIsBaseSurface(view.layer.backgroundColor))) return NO;
    BOOL owned = NO;
    for (UIResponder *r = host; r; r = r.nextResponder) {
        if ([r isKindOfClass:UIViewController.class] && SGRProfileVisibilityPage((id)r)) { owned = YES; break; }
    }
    if (!owned) return NO;
    CGFloat reach = 0;
    UIView *fade = nil;
    Class shape = NSClassFromString(@"_TtC7SwiftUIP33_A34643117F00277B93DEBAB70EC0697122_UIShapeHitTestingView");
    for (UIView *sibling in host.subviews) {
        CGRect part = sibling.frame;
        if (sibling == view || sibling == glass) continue;
        if (part.size.height >= 32 && part.size.width <= plate.size.width - 32 && CGRectContainsRect(plate, part))
            reach = MAX(0, (CGRectGetMaxY(plate) - CGRectGetMaxY(part)) - (CGRectGetMinY(part) - CGRectGetMinY(plate)));
        if ([sibling isKindOfClass:shape] && part.size.height <= 48 && fabs(part.size.width - plate.size.width) <= 1 &&
            fabs(CGRectGetMaxY(part) - CGRectGetMinY(plate)) <= 1) fade = sibling;
    }
    if (!glass) {
        glass = [SGRProfileActionGlass new];
        glass.userInteractionEnabled = NO;
        glass.accessibilityElementsHidden = YES;
        objc_setAssociatedObject(view, &glassKey, glass, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (view.layer.backgroundColor && SGIsBaseSurface(view.layer.backgroundColor)) {
        glass.fill = [UIColor colorWithCGColor:view.layer.backgroundColor];
        view.backgroundColor = nil;
    }
    if (glass.superview != host) [host insertSubview:glass belowSubview:view];
    CGRect frame = CGRectMake(plate.origin.x, plate.origin.y - reach, plate.size.width, plate.size.height + reach);
    if (!CGRectEqualToRect(glass.frame, frame)) glass.frame = frame;
    SGRSurfaceIn(glass, MIN(28, frame.size.height / 2));
    glass.fade = fade;
    return YES;
}

static void selectionPlate(UIView *view) {
    SGRProfileActionGlass *glass = objc_getAssociatedObject(view, &glassKey);
    if (!dressSelection(view, glass) && glass) {
        glass.fade = nil;
        [glass removeFromSuperview];
        if (!view.layer.backgroundColor) view.backgroundColor = glass.fill;
        objc_setAssociatedObject(view, &glassKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"SwiftUI._UIGraphicsView"), ^(UIView *view) { selectionPlate(view); });
}
