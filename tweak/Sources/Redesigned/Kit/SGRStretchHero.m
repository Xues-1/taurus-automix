// Adapted from upstream Vitrine's SGRStretchHero (21d46863), GPL-3.0.
#import "SGRStretchHero.h"
#import <objc/runtime.h>

const CGFloat SGRStretchHeroDissolve = 0.46;
static const CGFloat kScrimHeight = 140, kScrimAlpha = 0.28;
static void *kListContext = &kListContext;
static char kIndicator;

@interface SGRPageIndicator : NSObject
@property CGFloat offset, range, anchor;
@property CGFloat top, height;
@property CGFloat shift, anchorHeight;
@end
@implementation SGRPageIndicator @end

// The overlay's range changes as offscreen estimates become measured rows. Anchor the
// thumb at the last scroll position and interpolate to UIKit's actual endpoints.
CGRect SGRPageIndicatorFrame(UIView *indicator, CGRect frame) {
    UIScrollView *scroll = (id)indicator.superview;
    SGRPageIndicator *track = objc_getAssociatedObject(scroll, &kIndicator);
    if (!track || frame.size.width >= frame.size.height) return frame;
    UIEdgeInsets inset = scroll.adjustedContentInset;
    CGFloat viewport = scroll.bounds.size.height - inset.top - inset.bottom;
    CGFloat range = scroll.contentSize.height - viewport;
    CGFloat offset = scroll.contentOffset.y + inset.top;
    UIEdgeInsets margins = scroll.verticalScrollIndicatorInsets;
    CGFloat bottom = scroll.bounds.size.height - margins.bottom;
    CGFloat span = bottom - margins.top;
    // UIKit sets the model alpha to zero before the visible fade finishes.
    if (indicator.hidden || (indicator.alpha == 0 && indicator.layer.presentationLayer.opacity == 0) ||
        offset <= 0 || offset >= range || span <= 0) {
        track.range = 0;
        track.anchor = 0;
        return frame;
    }
    if (!track.range && !scroll.tracking && !scroll.decelerating) return frame;
    CGFloat y = frame.origin.y - scroll.bounds.origin.y;
    if (track.range && track.range != range) {
        // An update can remove the old anchor and move the offset back into the new range.
        // In that case the visible thumb, not the pruned offset, is the new starting point.
        track.anchor = track.offset < range ? track.offset : offset;
        track.shift = track.top - y + (offset - track.anchor) * (span - frame.size.height) / range;
        track.anchorHeight = track.height;
    }
    if (track.anchor) {
        CGFloat fraction = offset < track.anchor ? offset / track.anchor : (range - offset) / (range - track.anchor);
        y += track.shift * fraction;
        frame.size.height = MIN(span, track.anchorHeight + (frame.size.height - track.anchorHeight) * (1 - fraction));
        y = MAX(margins.top, MIN(y, bottom - frame.size.height));
        frame.origin.y = scroll.bounds.origin.y + y;
    }
    track.offset = offset;
    track.range = range;
    track.top = y;
    track.height = frame.size.height;
    return frame;
}

UIScrollView *SGRStretchHeroScrollAbove(UIView *view) {
    for (UIView *v = view.superview; v; v = v.superview) {
        if (![v isKindOfClass:UIScrollView.class]) continue;
        if (![v.accessibilityIdentifier isEqualToString:@"PCFFTabLayoutViewController.containerScrollView"])
            return (UIScrollView *)v;
        for (UIView *sibling in v.superview.subviews) {
            if ([sibling isKindOfClass:UIScrollView.class] &&
                [sibling.accessibilityIdentifier isEqualToString:@"PCFFTabLayoutViewController.overlayScrollView"])
                return (UIScrollView *)sibling;
        }
        return nil;
    }
    return nil;
}

@implementation SGRStretchHero {
    __weak UIScrollView *_list;
    SGRPageIndicator *_indicator;
    CALayer *_mask, *_opaque;
    CAGradientLayer *_fade;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.clipsToBounds = YES;
    _restHeight = frame.size.height;
    _content = [[UIView alloc] initWithFrame:self.bounds];
    _content.userInteractionEnabled = NO;
    [self addSubview:_content];
    _scrim = [CAGradientLayer layer];
    _scrim.zPosition = 1;
    _scrim.colors = @[(id)[UIColor colorWithWhite:0 alpha:kScrimAlpha].CGColor,
                     (id)UIColor.clearColor.CGColor];
    [self.layer addSublayer:_scrim];
    _mask = [CALayer layer];
    _opaque = [CALayer layer];
    _opaque.backgroundColor = UIColor.blackColor.CGColor;
    [_mask addSublayer:_opaque];
    _fade = [CAGradientLayer layer];
    _fade.colors = @[(id)UIColor.blackColor.CGColor, (id)[UIColor colorWithWhite:0 alpha:0.28].CGColor,
                     (id)UIColor.clearColor.CGColor];
    _fade.locations = @[@0, @0.62, @1];
    [_mask addSublayer:_fade];
    _stretchesContent = YES;
    _dissolves = YES;
    _content.layer.mask = _mask;
    return self;
}

static void detach(SGRStretchHero *hero, UIScrollView *list, SGRPageIndicator *indicator) {
    [list removeObserver:hero forKeyPath:@"contentOffset" context:kListContext];
    if (indicator && objc_getAssociatedObject(list, &kIndicator) == indicator)
        objc_setAssociatedObject(list, &kIndicator, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

- (void)dealloc {
    detach(self, _list, _indicator);
}

- (CGRect)restBounds {
    return CGRectMake(0, 0, self.bounds.size.width, _restHeight);
}

- (CGFloat)pull {
    if (!_list) return 0;
    CGFloat restOffset = -_list.adjustedContentInset.top;
    return MAX(0, restOffset - _list.contentOffset.y);
}

- (CGFloat)stretch {
    return MAX(0, self.bounds.size.height - _restHeight);
}

- (void)setDissolves:(BOOL)dissolves {
    if (_dissolves == dissolves) return;
    _dissolves = dissolves;
    _content.layer.mask = dissolves ? _mask : nil;
}

- (void)setStretchesContent:(BOOL)stretchesContent {
    if (_stretchesContent == stretchesContent) return;
    _stretchesContent = stretchesContent;
    [self setNeedsLayout];
}

- (void)setDissolveHeight:(CGFloat)dissolveHeight {
    if (_dissolveHeight == dissolveHeight) return;
    _dissolveHeight = dissolveHeight;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (_restHeight <= 0) return;
    CGFloat scale = _stretchesContent ? self.bounds.size.height / _restHeight : 1;
    CGRect rest = self.restBounds;
    CGFloat fade = (_dissolveHeight > 0 ? _dissolveHeight : round((_restHeight - _topOverhang) * SGRStretchHeroDissolve)) / scale;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _content.bounds = rest;
    _content.center = CGPointMake(CGRectGetMidX(rest), _stretchesContent ? self.bounds.size.height / 2
                                                                       : self.stretch + _restHeight / 2);
    _content.transform = CGAffineTransformMakeScale(scale, scale);
    _scrim.frame = CGRectMake(0, 0, rest.size.width, MIN(kScrimHeight, self.bounds.size.height));
    _mask.frame = rest;
    _opaque.frame = CGRectMake(0, 0, rest.size.width, _restHeight - fade);
    _fade.frame = CGRectMake(0, _restHeight - fade, rest.size.width, fade);
    [CATransaction commit];
}

- (void)sgr_place {
    if (!self.superview || _restHeight <= 0) return;
    CGFloat pull = self.pull;
    CGRect frame = CGRectMake(0, -pull - _topOverhang, self.superview.bounds.size.width, _restHeight + pull);
    if (!CGRectEqualToRect(self.frame, frame)) self.frame = frame;
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != kListContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    if (self.pull > 0 || self.stretch > 0) [self sgr_place];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    UIScrollView *list = self.window ? SGRStretchHeroScrollAbove(self) : nil;
    if (list == _list) return;
    detach(self, _list, _indicator);
    _list = list;
    _indicator = nil;
    if ([list.accessibilityIdentifier isEqualToString:@"PCFFTabLayoutViewController.overlayScrollView"]) {
        _indicator = [SGRPageIndicator new];
        objc_setAssociatedObject(list, &kIndicator, _indicator, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [list addObserver:self forKeyPath:@"contentOffset" options:0 context:kListContext];
    [self sgr_place];
}
@end
