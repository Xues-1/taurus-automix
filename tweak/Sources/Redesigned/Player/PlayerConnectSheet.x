#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Shared/Navigation/TabIcons.h"
#import "Player.h"

static char kMarkKey;
static const CGFloat kMinGlyph = 30, kMinCard = 80;
// The longest Spotify's glyph stays masked after the product goes (AirPods into their case) while Spotify has not drawn
// the device that took over: it takes about 1.2 s to, and shows its old glyph until then.
static const CFTimeInterval kRedrawWait = 5;

static void forEachLayer(CALayer *layer, NSUInteger depth, void (^fn)(CALayer *)) {
    fn(layer);
    if (depth) for (CALayer *sub in layer.sublayers) forEachLayer(sub, depth - 1, fn);
}

@interface SGRSheetMark : NSObject
@property (nonatomic, strong) UIImageView *glyph;
@property (nonatomic, strong) NSMapTable<CALayer *, CALayer *> *masks;
// What each masked layer showed when it was masked: Spotify drawing anew changes it.
@property (nonatomic, strong) NSMapTable<CALayer *, id> *contents;
@property (nonatomic) CFTimeInterval lost;
@property (nonatomic, strong) id observer;
@property (nonatomic, weak) UIViewController *picker;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic) BOOL reconciling;
- (void)watch:(CALayer *)layer key:(NSString *)key;
- (void)clearWatches;
- (void)maskGlyphs:(NSArray<CALayer *> *)acquired;
@end
static void markSheet(UIViewController *picker);
@implementation SGRSheetMark {
    NSMutableDictionary<NSString *, NSMutableSet<CALayer *> *> *_watched;
    BOOL _scheduled;
}
- (void)watch:(CALayer *)layer key:(NSString *)key {
    if (!_watched) _watched = [NSMutableDictionary dictionary];
    NSMutableSet *layers = _watched[key];
    if (!layers) _watched[key] = layers = [NSMutableSet set];
    if ([layers containsObject:layer]) return;
    [layers addObject:layer];
    [layer addObserver:self forKeyPath:key options:0 context:NULL];
}
- (void)clearWatches {
    for (NSString *key in _watched) for (CALayer *layer in _watched[key])
        [layer removeObserver:self forKeyPath:key];
    [_watched removeAllObjects];
}
- (void)invalidate {
    if (_scheduled || self.reconciling) return;
    _scheduled = YES;
    __weak SGRSheetMark *weakMark = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        SGRSheetMark *mark = weakMark;
        if (!mark || !mark->_scheduled) return;
        mark->_scheduled = NO;
        markSheet(mark.picker);
    });
}
- (void)observeValueForKeyPath:(NSString *)key ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (NSThread.isMainThread) [self invalidate];
    else dispatch_async(dispatch_get_main_queue(), ^{ [self invalidate]; });
}
- (void)maskGlyphs:(NSArray<CALayer *> *)acquired {
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *layer in _masks.keyEnumerator.allObjects) if (![acquired containsObject:layer]) {
        if (layer.mask == [_masks objectForKey:layer]) layer.mask = nil;
        [_masks removeObjectForKey:layer];
        [_contents removeObjectForKey:layer];
    }
    for (CALayer *layer in acquired) {
        if (!layer.mask) {
            CALayer *mask = [CALayer layer];
            [_masks setObject:mask forKey:layer];
            layer.mask = mask;
        }
        [_contents setObject:layer.contents ?: NSNull.null forKey:layer];
    }
    [CATransaction commit];
}
- (void)dealloc {
    [self clearWatches];
    if (_observer) [NSNotificationCenter.defaultCenter removeObserver:_observer];
    [self maskGlyphs:nil];
    [_glyph removeFromSuperview];
}
@end

static BOOL visible(CALayer *layer, SGRSheetMark *mark) {
    BOOL shown = YES;
    for (; layer; layer = layer.superlayer) {
        for (NSString *key in @[@"hidden", @"opacity", @"bounds", @"position"]) [mark watch:layer key:key];
        if (layer.hidden || layer.opacity <= 0) shown = NO;
        if (layer == mark.picker.view.layer) break;
    }
    return shown;
}

static CALayer *indicatorLayer(UIView *root, SGRSheetMark *mark, NSUInteger *shown) {
    __block UIView *found;
    __block NSUInteger count = 0;
    SGForEachView(root, ^(UIView *view) {
        [mark watch:view.layer key:@"sublayers"];
        // One indicator is several nested views named for it (its host, its view, its animation): only the outermost counts.
        if (found && [view isDescendantOfView:found]) return;
        if (SGClassNamed(view.class, @"PlayIndicator") && visible(view.layer, mark)) {
            found = view;
            count++;
        }
    });
    *shown = count;
    return count == 1 ? found.layer : nil;
}

static CALayer *playingCard(UIView *root, SGRSheetMark *mark, CALayer *indicator) {
    CGRect playing = [root.layer convertRect:indicator.bounds fromLayer:indicator];
    if (CGRectIsEmpty(playing)) return nil;
    __block CALayer *found;
    __block NSUInteger count = 0;
    forEachLayer(root.layer, NSUIntegerMax, ^(CALayer *card) {
        [mark watch:card key:@"sublayers"];
        if (card == root.layer || card == mark.glyph.layer) return;
        [mark watch:card key:@"backgroundColor"];
        if (!SGIsVisibleColor(card.backgroundColor) || !visible(card, mark)) return;
        CGRect frame = [root.layer convertRect:card.bounds fromLayer:card];
        if (frame.size.height >= kMinCard && CGRectContainsRect(frame, playing)) {
            found = card;
            count++;
        }
    });
    return count == 1 ? found : nil;
}

// With no play indicator at all (Spotify removes it while playback is paused, as iOS does when AirPods go into their case),
// the device playing is the sheet's topmost card: the highest layer with a background at least kMinCard tall. Two or more
// indicators stay ambiguous and nothing is drawn over.
static CALayer *topCard(UIView *root, SGRSheetMark *mark) {
    __block CALayer *found;
    __block CGFloat top = CGFLOAT_MAX;
    forEachLayer(root.layer, NSUIntegerMax, ^(CALayer *card) {
        [mark watch:card key:@"sublayers"];
        if (card == root.layer || card == mark.glyph.layer) return;
        [mark watch:card key:@"backgroundColor"];
        if (!SGIsVisibleColor(card.backgroundColor) || !visible(card, mark)) return;
        CGRect frame = [root.layer convertRect:card.bounds fromLayer:card];
        if (frame.size.height >= kMinCard && frame.origin.y < top) {
            found = card;
            top = frame.origin.y;
        }
    });
    return found;
}

static NSArray<CALayer *> *cardGlyphs(CALayer *card, SGRSheetMark *mark) {
    if (!card) return nil;
    CALayer *root = mark.picker.view.layer;
    CGRect cardFrame = [root convertRect:card.bounds fromLayer:card];
    NSMutableArray *glyphs = [NSMutableArray array];
    forEachLayer(root, NSUIntegerMax, ^(CALayer *layer) {
        if (!SGClassNamed(layer.class, @"ImageLayer")) return;
        [mark watch:layer key:@"contents"];
        [mark watch:layer key:@"mask"];
        if (!layer.contents || !visible(layer, mark)) return;
        CGRect frame = [root convertRect:layer.bounds fromLayer:layer];
        if (frame.size.width >= kMinGlyph && fabs(frame.size.width - frame.size.height) <= 1 &&
            CGRectContainsRect(cardFrame, frame) && CGRectGetMidX(frame) >= CGRectGetMidX(cardFrame))
            [glyphs addObject:layer];
    });
    if (!glyphs.count) return nil;
    for (CALayer *owned in mark.masks)
        if (owned.hidden || owned.opacity <= 0 || owned.mask != [mark.masks objectForKey:owned]) return nil;
    CALayer *first = glyphs.firstObject;
    CGRect location = [root convertRect:first.bounds fromLayer:first];
    for (CALayer *layer in glyphs)
        if ((layer.mask && layer.mask != [mark.masks objectForKey:layer]) ||
            !CGRectEqualToRect(location, [root convertRect:layer.bounds fromLayer:layer])) return nil;
    return glyphs;
}

// A layer whose card Spotify took out of the sheet shows nothing more, however unchanged it is.
static BOOL inSheet(CALayer *layer, SGRSheetMark *mark) {
    CALayer *root = mark.picker.view.layer;
    for (CALayer *up = layer; up; up = up.superlayer) if (up == root) return YES;
    return NO;
}

// With nothing to draw over the card (the product gone, or the card between two layouts), Spotify's masked glyph is
// still its old one until it draws the device that took over (new contents, or a new layer beside it): until then it
// stays masked under the product's glyph, at most kRedrawWait. Spotify then crossfades: the old layer stays masked
// until it has faded out, so it never shows. NO when nothing is masked.
// A card Spotify hides takes its glyph with it. Only hidden counts: a fading card's opacity is already 0 while it shows.
static BOOL cardHidden(CALayer *layer, SGRSheetMark *mark) {
    for (CALayer *up = layer.superlayer; up && up != mark.picker.view.layer; up = up.superlayer) {
        [mark watch:up key:@"hidden"];
        if (up.hidden) return YES;
    }
    return NO;
}

static BOOL holdGlyphs(SGRSheetMark *mark) {
    NSArray<CALayer *> *held = mark.masks.keyEnumerator.allObjects;
    if (!held.count) { mark.lost = 0; return NO; }
    CFTimeInterval now = CACurrentMediaTime();
    __weak SGRSheetMark *weakMark = mark;
    if (!mark.lost) {
        mark.lost = now;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((kRedrawWait + 0.1) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (weakMark.lost == now) [weakMark invalidate];
        });
    }
    BOOL expired = now - mark.lost >= kRedrawWait, redrawn = NO;
    for (CALayer *layer in held) {
        [mark watch:layer key:@"contents"];
        [mark watch:layer key:@"mask"];
        for (CALayer *up = layer.superlayer; up; up = up.superlayer) {
            [mark watch:up key:@"sublayers"];
            if (up == mark.picker.view.layer) break;
        }
        // Spotify taking the mask off shows its glyph again: the overlay goes at once, not after kRedrawWait.
        if (!inSheet(layer, mark) || cardHidden(layer, mark) || layer.mask != [mark.masks objectForKey:layer] ||
            (layer.contents ?: NSNull.null) != [mark.contents objectForKey:layer]) redrawn = YES;
        // Only a shown, unmasked sibling in the same place with something drawn is Spotify's new glyph: one it keeps
        // hidden, or places later, is not yet (watched, so it counts once it is).
        for (CALayer *beside in layer.superlayer.sublayers) {
            if (beside == layer || [held containsObject:beside] || !SGClassNamed(beside.class, @"ImageLayer")) continue;
            for (NSString *key in @[@"bounds", @"position", @"hidden", @"opacity", @"contents", @"mask"]) [mark watch:beside key:key];
            if (CGRectEqualToRect(beside.frame, layer.frame) && !beside.hidden && !beside.mask && beside.contents &&
                MAX(beside.opacity, (beside.presentationLayer ?: beside).opacity) > 0) redrawn = YES;
        }
    }
    if (!redrawn && !expired) return YES;
    [mark.glyph removeFromSuperview];
    NSMutableArray<CALayer *> *fading = [NSMutableArray array];
    if (!expired)
        for (CALayer *layer in held)
            // A layer Spotify hid shows nothing, so it is let go: kept masked, it would stop cardGlyphs from taking the
            // new one for all of kRedrawWait, with Spotify's own glyph showing meanwhile.
            if (inSheet(layer, mark) && !layer.hidden && !cardHidden(layer, mark) && layer.mask == [mark.masks objectForKey:layer] && (layer.contents ?: NSNull.null) == [mark.contents objectForKey:layer] &&
                (layer.presentationLayer ?: layer).opacity > 0) [fading addObject:layer];
    BOOL released = fading.count < held.count;
    [mark maskGlyphs:fading];
    // Opacity fades without telling anyone: looked at again shortly, until it has gone.
    if (fading.count)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [weakMark invalidate];
        });
    else mark.lost = 0;
    // A layer let go changes nothing watched: the new glyph is looked for again now, not at the next change.
    if (released)
        dispatch_async(dispatch_get_main_queue(), ^{ [weakMark invalidate]; });
    return YES;
}

static void markSheet(UIViewController *picker) {
    SGRSheetMark *mark = objc_getAssociatedObject(picker, &kMarkKey);
    if (!mark || mark.reconciling) return;
    mark.reconciling = YES;
    [mark clearWatches];
    UIView *root = picker.view;
    NSString *symbol = root.window ? SGRPlayerLocalProductSymbol() : nil;
    UIImage *image = symbol ? SGSymbolImage(symbol) : nil;
    NSUInteger indicators = 0;
    CALayer *indicator = image ? indicatorLayer(root, mark, &indicators) : nil;
    CALayer *card = indicator ? playingCard(root, mark, indicator) : image && !indicators ? topCard(root, mark) : nil;
    NSArray *acquired = cardGlyphs(card, mark);
    if (!acquired.count) {
        if (!holdGlyphs(mark)) [mark.glyph removeFromSuperview];
        mark.reconciling = NO;
        return;
    }
    mark.lost = 0;
    [mark maskGlyphs:acquired];
    UIImageView *glyph = mark.glyph;
    if (!glyph) {
        mark.glyph = glyph = [UIImageView new];
        glyph.contentMode = UIViewContentModeScaleAspectFit;
        glyph.userInteractionEnabled = NO;
        glyph.isAccessibilityElement = NO;
    }
    CALayer *drawn = acquired.firstObject;
    CGRect frame = [root.layer convertRect:drawn.bounds fromLayer:drawn];
    if (![mark.symbol isEqual:symbol] || !CGSizeEqualToSize(frame.size, glyph.frame.size)) {
        UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithPointSize:frame.size.height * 0.8
                                                                                           weight:UIImageSymbolWeightRegular];
        glyph.image = [image imageByApplyingSymbolConfiguration:size] ?: image;
        mark.symbol = symbol;
    }
    __block UIColor *ink;
    forEachLayer(indicator, 16, ^(CALayer *layer) {
        if ([layer isKindOfClass:CAShapeLayer.class]) {
            [mark watch:layer key:@"fillColor"];
            if (!ink && SGIsVisibleColor(((CAShapeLayer *)layer).fillColor))
                ink = [UIColor colorWithCGColor:((CAShapeLayer *)layer).fillColor];
        }
    });
    glyph.tintColor = ink ?: [UIColor colorWithRed:0.12 green:0.84 blue:0.38 alpha:1];
    glyph.frame = frame;
    if (glyph.superview != root) [root addSubview:glyph];
    else if (root.subviews.lastObject != glyph) [root bringSubviewToFront:glyph];
    mark.reconciling = NO;
}

%group ConnectSheet
%hook _TtC26Connect_DevicePickerUIImpl26DevicePickerViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    UIViewController *picker = (UIViewController *)self;
    SGRPlayerWatchProduct(picker, YES);
    SGRSheetMark *mark = [SGRSheetMark new];
    mark.masks = [NSMapTable strongToStrongObjectsMapTable];
    mark.contents = [NSMapTable strongToStrongObjectsMapTable];
    mark.picker = picker;
    __weak UIViewController *weakPicker = picker;
    mark.observer = [NSNotificationCenter.defaultCenter addObserverForName:SGRLocalProductChanged object:nil queue:nil
        usingBlock:^(NSNotification *note) { markSheet(weakPicker); }];
    objc_setAssociatedObject(picker, &kMarkKey, mark, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    markSheet(picker);
}

- (void)viewDidLayoutSubviews {
    %orig;
    markSheet((UIViewController *)self);
}

- (void)viewDidDisappear:(BOOL)animated {
    SGRPlayerWatchProduct((UIViewController *)self, NO);
    objc_setAssociatedObject(self, &kMarkKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig;
}
%end
%end

%ctor {
    if (!SGRedesignedUI()) return;
    Class picker = NSClassFromString(@"_TtC26Connect_DevicePickerUIImpl26DevicePickerViewController");
    if ([picker isSubclassOfClass:UIViewController.class]) { %init(ConnectSheet); }
}
