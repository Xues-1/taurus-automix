// Player redesign: previous, play and next as bare glyphs, the way the Music app draws them, and the
// timestamps under the slider in digits of one width, so they stop twitching every second.
//
// The glyphs are drawn over Spotify's controls rather than instead of them: each button keeps its
// action, its enabled state, its accessibility and the Gestures zones around it, and the glyph takes no
// touches. Previous and next get theirs inside the button's content view, so the button's own press
// and disabled look carry over; Spotify's icon under it goes transparent on every pass (SPTEncoreIconView
// is a Swift class, which SGRSuppress cannot keep). Play loses its white disc, a plain UIImageView the
// size of the button, which SGRSuppress keeps transparent, and the glyph over it follows the player's state.
//
// Tree (trees/clean/player/01.txt): PlaybackControlsElementsUnit's view holds
// id=SPTNowPlayingPreviousTrackButton 56x56 > UIView > StackView > StackView > SPTEncoreIconView (:257),
// id=SPTNowPlayingPlayButton (PlayButtonView 64x64, :266) > CondensedButton (a UIButton,
// objc-meta-Spotify.txt:207312) > UIImageView 64x64 and a hidden SpinnerView, next to a hidden UIView
// holding a UIImageView (:277), and id=SPTNowPlayingNextTrackButton. DurationElementUnit's view holds
// id=now-playing-time-take-label and id=now-playing-time-remaning-label, SPTEncoreLabels whose UILabel
// is id=...-internal (:227). The sticky header has a play button of its own (:492), which a search
// inside the unit's view never reaches.
#import <UIKit/UIGestureRecognizerSubclass.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Kit/SGRRefinements.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/Player/AudioQuality.h"
#import "Shared/Player/PlayerState.h"
#import "Player.h"
#import "PlayerMix.h"

static const CGFloat kSkipGlyphSize = 32, kPlayGlyphSize = 44;
// A spinner that is still up this long after a state change is buffering, not a track starting.
static const NSTimeInterval kSpinnerCheck = 0.6;

// After a tap the glyph shows what the tap asked for, and a state still saying the opposite is taken for
// one sent before the player caught up, for this long; after it the player's word is final.
static const NSTimeInterval kTapTrust = 0.6;

static char kPreviousKey, kNextKey, kPlayKey, kGlyphKey, kPlayButtonKey, kTapProxyKey, kTakeKey, kRemainingKey;
static NSHashTable<UIView *> *sg_playViews;
static CFTimeInterval sg_tappedUntil;
static CFTimeInterval sg_lastTapTime;
static BOOL sg_tappedPaused;
static NSUInteger sg_tapGen;
static BOOL sg_lastKnownPaused;
static BOOL sg_hasKnownPaused;
static __weak UIView *sg_controlsHost;

static id<SPTPlayer> activePlayer(void) {
    return (id<SPTPlayer>)(SGPublishedPlayer() ?: SGPlayer());
}

void SGRPlayerVanish(UIView *view) {
    if (!view) return;
    if (view.alpha != 0) view.alpha = 0;
    view.userInteractionEnabled = NO;
    view.accessibilityElementsHidden = YES;
}

static void logMissing(NSString *what) {
    static NSMutableSet<NSString *> *logged;
    if (!logged) logged = [NSMutableSet set];
    if ([logged containsObject:what]) return;
    [logged addObject:what];
    SGLog(@"redesign player: %@ not found, left as Spotify's", what);
}

SGRGlyphView *SGRPlayerGlyphFor(UIView *owner, const void *key, NSString *symbol, CGFloat size) {
    SGRGlyphView *glyph = objc_getAssociatedObject(owner, key);
    if (!glyph) {
        glyph = [[SGRGlyphView alloc] initWithSymbol:symbol pointSize:size weight:UIImageSymbolWeightRegular];
        objc_setAssociatedObject(owner, key, glyph, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return glyph;
}

static SGRGlyphView *glyphFor(UIView *owner, NSString *symbol, CGFloat size) {
    return SGRPlayerGlyphFor(owner, &kGlyphKey, symbol, size);
}

void SGRPlayerPlaceGlyph(UIView *view, UIView *host, CGFloat dy) {
    if (view.superview != host) {
        view.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin
                              | UIViewAutoresizingFlexibleTopMargin | UIViewAutoresizingFlexibleBottomMargin;
        [host addSubview:view];
    } else if (host.subviews.lastObject != view) {
        [host bringSubviewToFront:view];
    }
    view.center = CGPointMake(CGRectGetMidX(host.bounds), CGRectGetMidY(host.bounds) + dy);
}

// Centered by the autoresizing mask as well as here: the unit lays out before the buttons in its row
// have a size, so a center set then is the middle of nothing, (0, 0), and no later pass of the unit's
// comes to move it (trees/continuous/1.txt, 2026-09-17: glyphs at {-23.7, -14.7} in 56pt buttons).
static void keepOnTop(UIView *view, UIView *host) {
    SGRPlayerPlaceGlyph(view, host, 0);
}

#pragma mark - previous and next

static void skipGlyph(UIView *host, NSString *identifier, const void *findKey, NSString *symbol) {
    UIView *button = SGRFindByIdentifier(host, identifier, findKey);
    UIView *content = button.subviews.firstObject;
    if (!content) {
        logMissing(identifier);
        return;
    }
    static Class icon;
    if (!icon) icon = NSClassFromString(@"SPTEncoreIconView");
    SGRGlyphView *glyph = glyphFor(button, symbol, kSkipGlyphSize);
    SGForEachView(content, ^(UIView *view) {
        if (view != glyph && [view isKindOfClass:icon]) SGRPlayerVanish(view);
    });
    keepOnTop(glyph, content);
}

#pragma mark - play

static BOOL spinnerShowing(UIButton *button) {
    for (UIView *sub in button.subviews) {
        if (!sub.hidden && sub.alpha > 0.01 && [NSStringFromClass(sub.class) containsString:@"SpinnerView"]) return YES;
    }
    return NO;
}

static NSString *symbolFor(BOOL paused) {
    return paused ? @"play.fill" : @"pause.fill";
}

static void refreshPlayGlyph(BOOL animated) {
    SPTPlayerState *state = SGPlayerState() ?: [activePlayer() state];
    if (!state || !sg_playViews.count) return;
    CFTimeInterval now = CACurrentMediaTime();
    BOOL paused = state.isPaused;
    if (now < sg_tappedUntil) {
        if (paused != sg_tappedPaused) return;
        sg_tappedUntil = 0;
    }
    for (UIView *play in sg_playViews.allObjects) {
        SGRGlyphView *glyph = objc_getAssociatedObject(play, &kGlyphKey);
        UIButton *button = objc_getAssociatedObject(play, &kPlayButtonKey);
        if (!glyph) continue;
        if (button) {
            for (UIView *sub in button.subviews) {
                if ([sub isKindOfClass:UIImageView.class] && sub != glyph && CGSizeEqualToSize(sub.bounds.size, button.bounds.size)) SGRSuppress(sub);
            }
            keepOnTop(glyph, button);
        }
        glyph.alpha = (button && spinnerShowing(button)) ? 0 : 1;
        [glyph setSymbol:symbolFor(paused) animated:animated];
    }
}

// The player's state reaches the glyph a beat after the tap (the request goes through the player core
// and comes back as a state), which read as a slow button; Spotify's own disc turns at the touch. So the
// glyph turns at the touch too, to the opposite of what it shows, and the state settles it after.
// If Spotify's own button handler ignores or drops the tap, fall back directly to activePlayer().
static void playTapped(UIView *playView) {
    CFTimeInterval now = CACurrentMediaTime();
    if (now - sg_lastTapTime < 0.05) return;
    sg_lastTapTime = now;
    NSUInteger gen = ++sg_tapGen;
    SPTPlayerState *before = SGPlayerState() ?: [activePlayer() state];
    SGRGlyphView *tappedGlyph = objc_getAssociatedObject(playView, &kGlyphKey);
    BOOL wasPaused = before ? before.isPaused : [tappedGlyph.symbol isEqualToString:@"play.fill"];
    SGLog(@"redesign player: tap on %@ (wasPaused=%d, tracked=%d)", NSStringFromClass(playView.class), wasPaused, [sg_playViews containsObject:playView]);
    sg_tappedPaused = !wasPaused;
    sg_tappedUntil = now + kTapTrust;
    for (UIView *play in sg_playViews.allObjects) {
        SGRGlyphView *glyph = objc_getAssociatedObject(play, &kGlyphKey);
        if (glyph && glyph.alpha > 0) [glyph setSymbol:symbolFor(sg_tappedPaused) animated:YES];
    }
    if ([sg_playViews containsObject:playView]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.40 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (sg_tapGen != gen) return;
            id<SPTPlayer> player = activePlayer();
            SPTPlayerState *after = SGPlayerState() ?: ((player && [player respondsToSelector:@selector(state)]) ? [player state] : nil);
            if (player && after && after.isPaused == wasPaused) {
                if (wasPaused && [player respondsToSelector:@selector(resume:)]) [player resume:nil];
                else if (!wasPaused && [player respondsToSelector:@selector(pause:)]) [player pause:nil];
                SGLog(@"redesign player: fallback %@ via %@", wasPaused ? @"resume" : @"pause", NSStringFromClass([player class]));
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    refreshPlayGlyph(YES);
                });
            }
        });
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kTapTrust * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ refreshPlayGlyph(YES); });
}

@interface SGRPlayTapProxy : NSObject
@property (nonatomic, weak) UIView *playView;
- (void)sgr_playButtonTapped:(id)sender;
@end

@implementation SGRPlayTapProxy
- (void)sgr_playButtonTapped:(id)sender {
    if (self.playView) playTapped(self.playView);
}
@end

static void playGlyph(UIView *host) {
    UIView *play = SGRFindByIdentifier(host, @"SPTNowPlayingPlayButton", &kPlayKey);
    if (!play) {
        logMissing(@"SPTNowPlayingPlayButton");
        return;
    }
    // Before the player has reported a state the glyph could only guess, so the disc stays.
    SPTPlayerState *state = SGPlayerState() ?: [activePlayer() state];
    if (!state) return;
    UIButton *button = nil;
    for (UIView *sub in play.subviews) {
        if ([sub isKindOfClass:UIButton.class]) button = (UIButton *)sub;
    }
    if (!button) return;
    play.userInteractionEnabled = YES;
    button.enabled = YES;
    button.userInteractionEnabled = YES;
    if (!objc_getAssociatedObject(button, &kTapProxyKey)) {
        SGRPlayTapProxy *proxy = [SGRPlayTapProxy new];
        proxy.playView = play;
        [button addTarget:proxy action:@selector(sgr_playButtonTapped:) forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(button, &kTapProxyKey, proxy, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIImageView *disc = nil;
    for (UIView *sub in button.subviews) {
        if ([sub isKindOfClass:UIImageView.class] && CGSizeEqualToSize(sub.bounds.size, button.bounds.size)) disc = (UIImageView *)sub;
    }
    if (!disc) {
        logMissing(@"the play button's disc");
        return;
    }
    SGRSuppress(disc);
    // The holder Spotify crossfades a snapshot of the disc in when play turns to pause.
    for (UIView *sub in play.subviews) {
        if (object_getClass(sub) != UIView.class) continue;
        for (UIView *image in sub.subviews) {
            if ([image isKindOfClass:UIImageView.class]) SGRSuppress(image);
        }
    }

    // Inside the button, over the disc it replaces, so it follows the button's own press.
    SGRGlyphView *glyph = glyphFor(play, symbolFor(state.isPaused), kPlayGlyphSize);
    keepOnTop(glyph, button);
    if (!sg_playViews) sg_playViews = [NSHashTable weakObjectsHashTable];
    [sg_playViews addObject:play];
    objc_setAssociatedObject(play, &kPlayButtonKey, button, OBJC_ASSOCIATION_ASSIGN);
    refreshPlayGlyph(NO);

    static dispatch_once_t once;
    dispatch_once(&once, ^{ SGLog(@"redesign player: play glyph over %@ (disc %@ suppressed), spinner %@", NSStringFromClass(play.class), NSStringFromClass(disc.class), spinnerShowing(button) ? @"showing" : @"hidden"); });
}

void SGRPlayerPlayGlyphIn(UIView *host) {
    playGlyph(host);
}

%hook _TtC20NowPlaying_ModesImpl28PlaybackControlsElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (!host) return;
    // The unit lays out before its row does, and the glyphs are centered on the buttons in it.
    [SGRowIn(host) layoutIfNeeded];
    sg_controlsHost = host;
    skipGlyph(host, @"SPTNowPlayingPreviousTrackButton", &kPreviousKey, @"backward.fill");
    skipGlyph(host, @"SPTNowPlayingNextTrackButton", &kNextKey, @"forward.fill");
    playGlyph(host);
}
%end

@interface SGRPlayerControlsWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGRPlayerControlsWatcher

- (void)playerStateDidChange:(SPTPlayerState *)state {
    if (!sg_hasKnownPaused || state.isPaused != sg_lastKnownPaused) {
        sg_lastKnownPaused = state.isPaused;
        sg_hasKnownPaused = YES;
        sg_tapGen++;
    }
    // The first state can land after the controls laid out, which left the disc for want of one.
    if (!sg_playViews.count) [sg_controlsHost setNeedsLayout];
    refreshPlayGlyph(YES);
    // Spotify raises its spinner a moment after a state says loading, and drops it a moment after.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSpinnerCheck * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ refreshPlayGlyph(YES); });
}

@end

static SGRPlayerControlsWatcher *sg_controlsWatcher;

#pragma mark - times

static BOOL sg_rollingDigits;

static UILabel *monospaced(UIView *host, NSString *identifier, const void *findKey) {
    UILabel *label = (UILabel *)SGRFindByIdentifier(host, identifier, findKey);
    if (![label isKindOfClass:UILabel.class]) {
        logMissing(identifier);
        return nil;
    }
    if (sg_rollingDigits) SGRRollDigits(label);
    else SGRMonospacedDigits(label);
    return label;
}

// The action the play button's own UIButton sends (objc-methods.txt: -[PlayButtonView uiButtonTapped]).
// Only the player's button turns the glyph: the sticky header and every page with a play button of
// its own use the same class.
%hook _TtC28EncoreConsumerMobile_BaseKit14PlayButtonView
- (void)uiButtonTapped {
    %orig;
    UIView *view = (UIView *)self;
    if (![sg_playViews containsObject:view] && ![view.accessibilityIdentifier isEqualToString:@"SPTNowPlayingPlayButton"]) return;
    playTapped(view);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ SGLog(@"redesign player: play glyph turned at the tap"); });
}
%end

#pragma mark - tap to seek

// Spotify's slider only drags. A tap in the band around it seeks: anywhere across the duration unit's height,
// up to kSeekReach past either end of the bar, moving at most kSeekSlop and lifting within kSeekLongest. A tap
// on the thumb is the thumb's, and a tap on a time is Spotify's, which turns the remaining time into the length.
static const CGFloat kSeekReach = 12, kSeekSlop = 10, kThumbSlop = 6;
static const NSTimeInterval kSeekLongest = 0.5;
// The tap is played to the slider as a short drag, so Spotify's unit seeks the way it does at the end of one.
// Meanwhile the slider says it is still tracking, until the player's position is this near the place tapped or
// for this long at most, so the unit does not put the thumb back to the old place first. A drag that did not
// seek by kSeekCheck is seeked directly.
static const NSInteger kSeekNear = 1500;
static const NSTimeInterval kSeekHold = 2, kSeekCheck = 1;

static char kSliderKey, kSeekTapKey, kTakeTimeKey, kRemainingTimeKey;
static __weak UISlider *sg_seekSlider;
static NSInteger sg_seekTarget;
static CFTimeInterval sg_seekHeldUntil;

static CGFloat thumbCentre(UISlider *slider, float value) {
    CGRect bounds = slider.bounds;
    return CGRectGetMidX([slider thumbRectForBounds:bounds trackRect:[slider trackRectForBounds:bounds] value:value]);
}

// Where along the song a point on the slider is, over the thumb's travel rather than the slider's width, so
// either end of the bar is the song's start or end exactly.
CGFloat SGRSeekShareAt(UISlider *slider, CGPoint point) {
    CGFloat start = thumbCentre(slider, slider.minimumValue), end = thumbCentre(slider, slider.maximumValue);
    if (end - start < 1) return NAN;
    return MIN(1, MAX(0, (point.x - start) / (end - start)));
}

// Whether a tap at `point` in the duration unit's view seeks.
BOOL SGRSeekTapLands(UIView *unit, UISlider *slider, CGPoint point) {
    if (!slider.window || !slider.enabled || ![slider isDescendantOfView:unit] || !CGRectContainsPoint(unit.bounds, point)) return NO;
    CGRect bar = [unit convertRect:slider.bounds fromView:slider];
    if (point.x < CGRectGetMinX(bar) - kSeekReach || point.x > CGRectGetMaxX(bar) + kSeekReach) return NO;
    CGRect bounds = slider.bounds;
    CGRect thumb = [slider thumbRectForBounds:bounds trackRect:[slider trackRectForBounds:bounds] value:slider.value];
    if (CGRectContainsPoint(CGRectInset([unit convertRect:thumb fromView:slider], -kThumbSlop, -kThumbSlop), point)) return NO;
    for (UIView *time in @[SGRFindByIdentifier(unit, @"now-playing-time-take-label", &kTakeTimeKey) ?: NSNull.null,
                           SGRFindByIdentifier(unit, @"now-playing-time-remaning-label", &kRemainingTimeKey) ?: NSNull.null]) {
        if ([time isKindOfClass:UIView.class] && !time.hidden && CGRectContainsPoint([unit convertRect:time.bounds fromView:time], point)) return NO;
    }
    return YES;
}

static BOOL seekHeld(void) {
    if (!sg_seekHeldUntil) return NO;
    NSInteger at = SGKaraokePositionMs();
    if (CACurrentMediaTime() < sg_seekHeldUntil && (at < 0 || labs(at - sg_seekTarget) >= kSeekNear)) return YES;
    sg_seekHeldUntil = 0;
    return NO;
}

// Whether Spotify listens to the slider's control events, which is how a played drag reaches it.
static BOOL listensToSlider(UISlider *slider) {
    __block BOOL listens = NO;
    [slider enumerateEventHandlers:^(UIAction *action, id target, SEL selector, UIControlEvents events, BOOL *stop) {
        if (events & (UIControlEventTouchUpInside | UIControlEventValueChanged)) listens = *stop = YES;
    }];
    return listens;
}

static void seekTo(UISlider *slider, CGFloat share) {
    SPTPlayerState *state = SGPlayerState();
    if (!state || state.duration <= 0 || isnan(share)) return;
    NSInteger ms = (NSInteger)(share * state.duration * 1000);
    SGPlayFeedback(SGFeedbackSkip);
    BOOL played = listensToSlider(slider);
    static NSUInteger logged;
    if (logged++ < 3) SGLog(@"redesign player: a tap seeks to %.3f of the song, %@", share, played ? @"played to the slider as a drag" : @"directly (nothing listens to the slider)");
    if (!played) {
        SGKaraokeSeek(ms);
        return;
    }
    [slider setValue:slider.minimumValue + share * (slider.maximumValue - slider.minimumValue) animated:NO];
    sg_seekSlider = slider;
    sg_seekTarget = ms;
    sg_seekHeldUntil = CACurrentMediaTime() + kSeekHold;
    [slider sendActionsForControlEvents:UIControlEventTouchDown];
    [slider sendActionsForControlEvents:UIControlEventValueChanged];
    [slider sendActionsForControlEvents:UIControlEventTouchUpInside];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSeekCheck * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        NSInteger at = SGKaraokePositionMs();
        if (sg_seekTarget != ms || at < 0 || labs(at - ms) < kSeekNear) return;
        SGLog(@"redesign player: the played drag did not seek (at %ld ms, not %ld), seeking directly", (long)at, (long)ms);
        sg_seekHeldUntil = 0;
        SGKaraokeSeek(ms);
    });
}

// A recognizer of its own rather than a tap: UIKit lets a slider keep a single tap from a tap recognizer
// over it, and the band reaches past the slider.
@interface SGRSeekTap : UIGestureRecognizer
@property (nonatomic, weak) UISlider *slider;
@end

@implementation SGRSeekTap {
    CGPoint _start;
    CFTimeInterval _began;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    UIView *unit = self.view;
    UITouch *touch = touches.anyObject;
    CGPoint point = [touch locationInView:unit];
    if (touches.count > 1 || [event touchesForGestureRecognizer:self].count > 1 || !SGRSeekTapLands(unit, self.slider, point)) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }
    UIView *badge = SGAudioQualityShownBadge(unit);
    if (badge && CGRectContainsPoint([badge convertRect:badge.bounds toView:unit], point)) {
        self.state = UIGestureRecognizerStateFailed;
        return;
    }
    _start = point;
    _began = CACurrentMediaTime();
}

- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    CGPoint point = [touches.anyObject locationInView:self.view];
    if (hypot(point.x - _start.x, point.y - _start.y) > kSeekSlop) self.state = UIGestureRecognizerStateFailed;
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    BOOL tap = CACurrentMediaTime() - _began <= kSeekLongest;
    self.state = tap ? UIGestureRecognizerStateEnded : UIGestureRecognizerStateFailed;
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    self.state = UIGestureRecognizerStateFailed;
}

- (void)sgr_seek {
    UISlider *slider = self.slider;
    if (slider) seekTo(slider, SGRSeekShareAt(slider, [self.view convertPoint:_start toView:slider]));
}
@end

static const CGFloat kTimesDrop = 7.3, kScrubTimeDrop = 3.0;
static char kScrubColorKey;

static UIColor *barFillTint(BOOL lit) {
    return [UIColor colorWithWhite:1 alpha:lit ? 1.0 : (SGRIncreaseContrast() ? 0.85 : 0.60)];
}

static UIColor *barTrackTint(void) {
    return [UIColor colorWithWhite:1 alpha:SGRIncreaseContrast() ? 0.35 : 0.20];
}

static CGAffineTransform timesDropTransform(BOOL scrubbing) {
    return CGAffineTransformMakeTranslation(0, kTimesDrop + (scrubbing && !SGRReduceMotion() ? kScrubTimeDrop : 0));
}

static void brightenTimeLabel(UILabel *label, BOOL on, BOOL animated) {
    if (![label isKindOfClass:UILabel.class]) return;
    UIColor *kept = objc_getAssociatedObject(label, &kScrubColorKey);
    UIColor *to = on ? SGRPrimary() : kept;
    if (on && !kept && label.textColor) objc_setAssociatedObject(label, &kScrubColorKey, label.textColor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!on) objc_setAssociatedObject(label, &kScrubColorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!to || [label.textColor isEqual:to]) return;
    if (!animated || !label.window) {
        label.textColor = to;
        return;
    }
    [UIView transitionWithView:label duration:on ? 0.2 : SGRCrossfade
        options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState
        animations:^{ label.textColor = to; } completion:nil];
}

static UIView *durationHostForSlider(UISlider *slider) {
    for (UIView *v = slider.superview; v; v = v.superview) {
        if (SGRFindByIdentifier(v, @"now-playing-time-take-label-internal", &kTakeKey)) return v;
    }
    return nil;
}

static void updateTimesForSlider(UISlider *slider, BOOL scrubbing, BOOL animated) {
    UIView *host = durationHostForSlider(slider);
    if (!host) return;
    UILabel *taken = (UILabel *)SGRFindByIdentifier(host, @"now-playing-time-take-label-internal", &kTakeKey);
    UILabel *remaining = (UILabel *)SGRFindByIdentifier(host, @"now-playing-time-remaning-label-internal", &kRemainingKey);
    CGAffineTransform t = timesDropTransform(scrubbing);
    void (^apply)(void) = ^{
        if ([taken isKindOfClass:UILabel.class]) taken.transform = t;
        if ([remaining isKindOfClass:UILabel.class]) remaining.transform = t;
    };
    if (animated && host.window && !SGRReduceMotion()) {
        [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:apply completion:nil];
    } else {
        apply();
    }
    if ([taken isKindOfClass:UILabel.class]) brightenTimeLabel(taken, scrubbing, animated);
    if ([remaining isKindOfClass:UILabel.class]) brightenTimeLabel(remaining, scrubbing, animated);
}

static void watchSlider(UIView *host) {
    UISlider *slider = (UISlider *)SGRFindByIdentifier(host, @"SPTNowPlayingSliderV2", &kSliderKey);
    if (![slider isKindOfClass:UISlider.class]) return;
    SGRSeekTap *tap = objc_getAssociatedObject(host, &kSeekTapKey);
    if (!tap) {
        tap = [[SGRSeekTap alloc] initWithTarget:nil action:nil];
        [tap addTarget:tap action:@selector(sgr_seek)];
        [host addGestureRecognizer:tap];
        objc_setAssociatedObject(host, &kSeekTapKey, tap, OBJC_ASSOCIATION_ASSIGN);
        SGLog(@"redesign player: a tap around the progress bar seeks");
    }
    tap.slider = slider;
    // Music's look, asked from a pass outside the slider's own layout.
    slider.minimumTrackTintColor = barFillTint(slider.isTracking);
    slider.maximumTrackTintColor = barTrackTint();
    slider.thumbTintColor = slider.isTracking ? UIColor.whiteColor : UIColor.clearColor;
}

// Music's scrubber: the volume row's numbers again — a 7pt capsule at rest, 18pt while held, translucent white fill
// over a dimmed capsule, and the thumb white while held, gone at rest. The tints are set from the watch
// pass, the window attach and the tracking calls only: setting a slider tint inside its own layout lays
// it out again and again, and the app hangs.
static const CGFloat kSeekTrackRest = 7, kSeekTrackHeld = 18;

%hook _TtCO17NowPlaying_ECMKit11ProgressBar6Slider
- (BOOL)isTracking {
    return ((UISlider *)self == sg_seekSlider && seekHeld()) || %orig;
}
- (void)layoutSubviews {
    %orig;
    SGRPlayerMixSliderLaidOut((UISlider *)self, NO);
}
- (CGRect)trackRectForBounds:(CGRect)bounds {
    CGRect track = %orig;
    UISlider *slider = (UISlider *)self;
    CGFloat height = slider.isTracking ? kSeekTrackHeld : kSeekTrackRest, midY = CGRectGetMidY(track);
    return CGRectMake(track.origin.x, midY - height / 2, track.size.width, height);
}
- (void)didMoveToWindow {
    %orig;
    UISlider *slider = (UISlider *)self;
    slider.minimumTrackTintColor = barFillTint(slider.isTracking);
    slider.maximumTrackTintColor = barTrackTint();
    slider.thumbTintColor = slider.isTracking ? UIColor.whiteColor : UIColor.clearColor;
}
- (BOOL)beginTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    BOOL began = %orig;
    if (began) {
        UISlider *slider = (UISlider *)self;
        slider.minimumTrackTintColor = barFillTint(YES);
        slider.maximumTrackTintColor = barTrackTint();
        slider.thumbTintColor = UIColor.whiteColor;
        updateTimesForSlider(slider, YES, YES);
        [slider setNeedsLayout];
    }
    return began;
}
- (void)endTrackingWithTouch:(UITouch *)touch withEvent:(UIEvent *)event {
    %orig;
    UISlider *slider = (UISlider *)self;
    slider.minimumTrackTintColor = barFillTint(NO);
    slider.maximumTrackTintColor = barTrackTint();
    slider.thumbTintColor = UIColor.clearColor;
    updateTimesForSlider(slider, NO, YES);
    [slider setNeedsLayout];
}
- (void)cancelTrackingWithEvent:(UIEvent *)event {
    %orig;
    UISlider *slider = (UISlider *)self;
    slider.minimumTrackTintColor = barFillTint(NO);
    slider.maximumTrackTintColor = barTrackTint();
    slider.thumbTintColor = UIColor.clearColor;
    updateTimesForSlider(slider, NO, YES);
    [slider setNeedsLayout];
}
%end

%hook _TtC20NowPlaying_ModesImpl19DurationElementUnit
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (!host) return;
    watchSlider(host);
    UILabel *taken = monospaced(host, @"now-playing-time-take-label-internal", &kTakeKey);
    UILabel *remaining = monospaced(host, @"now-playing-time-remaning-label-internal", &kRemainingKey);
    UISlider *slider = (UISlider *)SGRFindByIdentifier(host, @"SPTNowPlayingSliderV2", &kSliderKey);
    BOOL scrubbing = [slider isKindOfClass:UISlider.class] && slider.isTracking;
    CGAffineTransform t = timesDropTransform(scrubbing);
    if (taken && !CGAffineTransformEqualToTransform(taken.transform, t)) taken.transform = t;
    if (remaining && !CGAffineTransformEqualToTransform(remaining.transform, t)) remaining.transform = t;
    SGAudioQualityPlaceRedesignedBadge(host, kTimesDrop);
    // Whether Spotify's font has digits of one width shows in the descriptor's feature settings.
    if (!taken) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ SGLog(@"redesign player: monospaced times in %@ %.0fpt, features %@", taken.font.fontName, taken.font.pointSize, taken.font.fontDescriptor.fontAttributes[UIFontDescriptorFeatureSettingsAttribute]); });
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    sg_rollingDigits = SGEnabled(SGRKeyPlayerRollingDigits);
    SGAudioQualitySetRedesignedGlass(SGRGlassEffect, SGRStoredGlassMaterial() == SGRGlassMaterialClear);
    %init;
    sg_controlsWatcher = [SGRPlayerControlsWatcher new];
    SGAddPlayerStateObserver(sg_controlsWatcher);
    SGRequireClasses(@[
        @"_TtC20NowPlaying_ModesImpl28PlaybackControlsElementsUnit",
        @"_TtC20NowPlaying_ModesImpl19DurationElementUnit",
        @"_TtC28EncoreConsumerMobile_BaseKit14PlayButtonView",
        @"SPTEncoreIconView",
        @"_TtCO17NowPlaying_ECMKit11ProgressBar6Slider",
    ]);
}
