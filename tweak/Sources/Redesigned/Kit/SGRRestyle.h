#import <UIKit/UIKit.h>

#pragma mark - views

void SGRSuppress(UIView *view);

void SGRMonospacedDigits(UILabel *label);

BOOL SGRObserveImage(UIImageView *view, void (^changed)(UIImageView *view));

BOOL SGRObserveLayout(UIView *view, void (^laidOut)(UIView *view));

UIView *SGRFindByIdentifier(UIView *root, NSString *identifier, const void *cacheKey);

static inline CGRect SGRVisibleRectInWindow(UIView *view) {
    UIWindow *window = view.window;
    if (!window) return CGRectNull;
    CGRect remaining = CGRectIntersection(window.bounds, [view convertRect:view.bounds toView:window]);
    for (UIView *v = view; v; v = v.superview) {
        if (v.hidden || v.alpha <= 0 || CGRectIsEmpty(remaining)) return CGRectNull;
        if (v != view && v != window && v.clipsToBounds)
            remaining = CGRectIntersection(remaining, [v convertRect:v.bounds toView:window]);
    }
    return remaining;
}

@interface SGRShadowPlate : UIView
@property (nonatomic) CGFloat cornerRadius;   // SGRRadiusArtwork unless set
@end
SGRShadowPlate *SGRShadowPlateIn(UIView *host, const void *key);

#pragma mark - Spotify's controls and pages

void SGRClearCellPaint(UIView *cell);

void SGRActivate(UIView *source);

BOOL SGRFire(UIControl *control);
BOOL SGRIsTrackContent(UIView *content);
