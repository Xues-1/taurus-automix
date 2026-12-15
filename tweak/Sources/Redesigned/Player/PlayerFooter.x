// Player redesign: the footer as the Music app's row of three glyphs, lyrics, devices and queue, spread
// evenly across the player, and no share button.
//
// Spotify's footer is Connect with the device's name at the leading edge, share, and the queue at the
// trailing edge. Connect and the queue stay Spotify's controls (the device sheet, the remote device
// tint, the Jam avatars) and are only moved, by a translation of the arranged view that holds each: a
// transform survives the stack view laying them out again, and moving the holder keeps its touches
// inside its own bounds. The device name goes transparent, since the glyph alone sits in the middle, and
// Connect's holder takes touches only in a square over the glyph (SGRPlayerCoverConnect).
// Both draw the Music app's glyphs, AirPlay audio and a bulleted list (issue #109): a stand-in inside each of
// Spotify's glyph views, so it is hidden, faded and pulsed with Spotify's own, while Spotify's drawing goes
// clear at its source. Music app icons on the Player page (SGRKeyPlayerMusicIcons) switches the stand-ins off
// and on while the player is open; the row's places, the hidden device name and the touch square stay.
#import <substrate.h>
#import <AVFoundation/AVFoundation.h>
#import <stdatomic.h>
#import <objc/message.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Kit/SGRPress.h"
#import "Headers/SPTEncoreIconView.h"
#import "Shared/Navigation/TabIcons.h"
#import "Shared/Navigation/Links.h"
#import "Shared/Player/PlayerState.h"
#import "Player.h"
#import "PlayerQueue.h"
#import "PlayerConnectVolume.h"
#import "PlayerRouteModel.h"

static inline BOOL SGRPlayerTwoColumns(void) { return NO; }
static inline void SGRPlayerShowQueue(UIView *from, BOOL animated) {
    (void)from; (void)animated;
    SGRPlayerToggleQueuePage();
}
static inline void SGRPlayerToggleQueueSide(void) { SGRPlayerToggleQueuePage(); }
static inline UIMenu *SGRPlayerLyricsHoldMenu(UIView *glyph) { (void)glyph; return nil; }
static inline void SGRShownTitleRestyle(void) {}
static inline void SGRVanish(UIView *view) { SGRPlayerVanish(view); }

static const CGFloat kLyricsGlyphSize = 20;
static const UIImageSymbolWeight kFooterGlyphWeight = UIImageSymbolWeightSemibold;
static const CGFloat kFooterPlatter = 44;
static NSString *const kLyricsSymbol = @"quote.bubble", *const kLyricsSymbolOpen = @"quote.bubble.fill";
static NSString *lyricsEncore(BOOL open) { return open ? @"quoteActive" : @"quote"; }
static const CGFloat kQuoteScale = 0.875;
static const CGFloat kEncoreGlyphSide = 18;
static const CGFloat kLeading = 0.216, kMiddle = 0.5, kTrailing = 0.784;
static const CGFloat kGlyphMaxWidth = 30;

static const CGFloat kRowAboveSafeArea = 32, kRowMinBottom = 34;
static const CGFloat kControlsShare = 0.3;
static const CGFloat kVolumeMargin = 24;
static const CGFloat kVolumeLift = 10;

static NSString *const kConnectSymbol = @"airplayaudio", *const kQueueSymbol = @"list.bullet";

static char kConnectKey, kShareKey, kTrimmerKey, kSharedByKey, kQueueKey, kQueueIconKey, kLyricsGlyphKey, kReachKey, kRowKey;
static char kQueueGlyphKey, kModelMenuKey;
static __weak SGRGlyphButton *sg_queueGlyph;
static __weak UIView *sg_footerHost;
static BOOL sg_playerIsVisible;

typedef NS_ENUM(NSUInteger, ProductSource) {
    PortSource, FlagSource, NameSource, StoredSource, SystemRouteSource, AVOutputSource, BLESource, DirectSource, RouteKindSource
};
static NSHashTable<SGRGlyphButton *> *sg_routeButtons;
static NSHashTable<UIImageView *> *sg_connectViews;
static __weak UIView *sg_routeOwner;
static __weak UIViewController *sg_sheet;
static NSString *sg_portID;
static NSString *sg_lastBluetoothUID;
static NSUInteger sg_routeGeneration, sg_holdTicket;
static BOOL sg_connectDrawDeferred;
static NSString *sg_portSymbol, *sg_remoteSymbol;
static NSString *sg_portType;
static ProductSource sg_portSource;
static NSString *sg_sheetSymbol;
static NSUInteger sg_sheetSymbolEpoch;
static _Atomic BOOL sg_backgrounded;
static _Atomic BOOL sg_routeActive;
NSNotificationName const SGRLocalProductChanged = @"SGRLocalProductChanged";

static const CGFloat kFooterInkAdd = 0.46;
static NSHashTable<SGRGlyphView *> *sg_standIns;

static UIColor *footerRest(UIView *view) {
    CGFloat floorAlpha = SGRIncreaseContrast() ? CGColorGetAlpha(SGRSecondary().CGColor) : kFooterInkAdd;
    return SGRInkPlainColor(view, floorAlpha, kFooterInkAdd);
}

static void footerWeight(SGRGlyphButton *button) {
    button.glyph.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:kLyricsGlyphSize
                                                                                                weight:kFooterGlyphWeight];
    [button.glyph sizeToFit];
    button.largeContentImage = button.glyph.image;
    [button invalidateIntrinsicContentSize];
    [button setNeedsLayout];
}

static NSHashTable<UIView *> *sg_queueStoodIn;

static void refreshFooter(void) {
    UIView *host = sg_footerHost;
    if (!sg_playerIsVisible || !host.window) return;
    [host.superview setNeedsLayout];
    [host setNeedsLayout];
    [host.superview layoutIfNeeded];
    [host layoutIfNeeded];
    UIView *connect = SGRFindByIdentifier(host, @"Components.ConnectButtonOutputSwitcher", &kConnectKey);
    [connect setNeedsLayout];
    [connect layoutIfNeeded];
}

@interface SGRFooterStateWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGRFooterStateWatcher
{
    NSUInteger _refreshGeneration;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    NSUInteger generation = ++_refreshGeneration;
    for (NSNumber *delay in @[@0, @0.2, @0.7]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (generation == self->_refreshGeneration) refreshFooter();
        });
    }
}
@end

static SGRFooterStateWatcher *sg_footerStateWatcher;
static BOOL sg_idleTimerOwned;
static BOOL sg_idleTimerWasDisabled;

static void updatePlayerIdleTimer(void) {
    UIApplication *application = UIApplication.sharedApplication;
    if (sg_playerIsVisible) {
        if (!sg_idleTimerOwned) {
            sg_idleTimerWasDisabled = application.idleTimerDisabled;
            sg_idleTimerOwned = YES;
        }
        application.idleTimerDisabled = !SGEnabled(SGRKeyPlayerAllowAutoLock);
    } else if (sg_idleTimerOwned) {
        application.idleTimerDisabled = sg_idleTimerWasDisabled;
        sg_idleTimerOwned = NO;
    }
}

static UIView *arrangedAround(UIView *view, UIView *host) {
    for (UIView *v = view; v && v != host; v = v.superview) {
        if ([v.superview isKindOfClass:UIStackView.class]) return v;
    }
    return nil;
}

// The footer arranges the chip's ElementView before Campfire supplies its content. Swift's lazy
// optional can hold a sentinel, so compare identity with live arranged views, never message the slot.
static UIView *sharedBySlot(id unit, UIStackView *row) {
    Ivar slot = class_getInstanceVariable(object_getClass(unit), "$__lazy_storage_$_sharedByChip");
    if (!slot) return nil;
    const void *value;
    ptrdiff_t offset = ivar_getOffset(slot);
    if (offset < 0 || (size_t)offset + sizeof(value) > class_getInstanceSize(object_getClass(unit))) return nil;
    memcpy(&value, (const uint8_t *)(__bridge const void *)unit + offset, sizeof(value));
    for (UIView *view in row.arrangedSubviews)
        if ((__bridge const void *)view == value) return view;
    return nil;
}

static CGFloat untransformedX(UIView *arranged, UIView *view, CGPoint point, UIView *host) {
    CGPoint local = [view convertPoint:point toView:arranged];
    CGPoint inRow = CGPointMake(arranged.center.x + local.x - CGRectGetMidX(arranged.bounds), arranged.center.y);
    return [arranged.superview convertPoint:inRow toView:host].x;
}

static CGFloat moveTo(UIView *arranged, UIView *view, CGPoint point, UIView *host, CGFloat x) {
    if (!arranged) return -1;
    CGFloat from = untransformedX(arranged, view, point, host);
    CGAffineTransform transform = CGAffineTransformMakeTranslation(round(x - from), 0);
    if (!CGAffineTransformEqualToTransform(arranged.transform, transform)) arranged.transform = transform;
    return from;
}

#import "Redesigned/Player/PlayerFooterGlyphs.inc"

#define SGRFooterEncoreClass %c(SPTEncoreIconView)
#import "Redesigned/Player/PlayerFooterDisc.inc"
#undef SGRFooterEncoreClass

#import "Redesigned/Player/PlayerFooterLyrics.inc"

static BOOL routeActive(void) {
    BOOL active = !atomic_load(&sg_backgrounded) && UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    atomic_store(&sg_routeActive, active);
    return active;
}

static BOOL routeNotificationActive(void) {
    if (atomic_load(&sg_backgrounded)) return NO;
    return NSThread.isMainThread ? routeActive() : atomic_load(&sg_routeActive);
}

static NSString *portSymbol(NSString *port);

#import "Redesigned/Player/PlayerFooterStandIns.inc"
#import "Redesigned/Player/PlayerFooterProducts.inc"

NSString *SGRPlayerLocalProductSymbol(void) {
    return sg_sheetSymbolEpoch == SGRAppleProductsEpoch() ? sg_sheetSymbol : nil;
}

static BOOL carPlayPort(NSString *port) {
    return [port isEqual:AVAudioSessionPortCarAudio];
}

static void publishSymbol(NSString *symbol, NSString *port, NSUInteger epoch) {
    if (epoch != SGRAppleProductsEpoch()) return;
    if (([symbol isEqual:portSymbol(port)] && !carPlayPort(port)) || [symbol isEqual:@"headphones"] || [symbol isEqual:kConnectSymbol] ||
        [symbol isEqual:@"person.2.fill"]) symbol = nil;
    BOOL sameEpoch = sg_sheetSymbolEpoch == epoch;
    sg_sheetSymbolEpoch = epoch;
    if ((!symbol || sameEpoch) && (symbol == sg_sheetSymbol || [symbol isEqual:sg_sheetSymbol])) return;
    sg_sheetSymbol = [symbol copy];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRLocalProductChanged object:nil];
}

static void clearPort(NSUInteger epoch) {
    sg_portID = nil;
    sg_portSymbol = nil;
    sg_portSource = PortSource;
    publishSymbol(nil, nil, epoch);
    SGRPlayerRefreshConnect();
}

static void stopHiddenProducts(NSUInteger epoch) {
    SGRAppleProductsStop();
    if (bluetoothPort(sg_portType)) clearPort(epoch);
}

static NSString *sheetProduct(void) {
    return (sg_portSource != PortSource && sg_portSource != RouteKindSource) || carPlayPort(sg_portType) ? sg_portSymbol : nil;
}

static void requestRoute(BOOL resolveProduct);

static BOOL holdFirstSight(AVAudioSessionPortDescription *device) {
    NSTimeInterval hold = bluetoothPort(device.portType) ? SGRAppleProductHold(device.UID) : 0;
    if (hold <= 0) return NO;
    NSUInteger ticket = ++sg_holdTicket;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(hold * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (ticket == sg_holdTicket) requestRoute(YES);
    });
    return YES;
}

static void requestRoute(BOOL resolveProduct) {
    if (!routeActive()) return;
    NSUInteger generation = ++sg_routeGeneration;
    NSUInteger epoch = SGRAppleProductsEpoch();
    id remote;
    BOOL elsewhere = SGRConnectObserve(&remote);
    if (epoch != SGRAppleProductsEpoch() || generation != sg_routeGeneration) return;
    sg_remoteSymbol = remoteSymbol(remote);
    if (!SGEnabled(SGRKeyPlayerMusicIcons)) {
        SGRAppleProductsStop();
        sg_portType = nil;
        sg_lastBluetoothUID = nil;
        clearPort(epoch);
        return;
    }
    AVAudioSessionPortDescription *device = AVAudioSession.sharedInstance.currentRoute.outputs.firstObject;
    NSString *port = device.portType;
    sg_portType = port;
    BOOL bluetooth = bluetoothPort(port);
    sg_lastBluetoothUID = bluetooth ? [device.UID copy] : nil;
    NSString *currentUID = bluetooth ? (device.UID.length ? device.UID : nil) : (device.UID ?: port);
    BOOL visible = sg_routeOwner.window || sg_sheet;
    if (bluetooth && !visible) { stopHiddenProducts(epoch); return; }
    BOOL terminal = !elsewhere && resolveProduct && bluetooth && SGRAppleProductsTerminal(epoch);
    if (elsewhere || terminal) resolveProduct = NO;
    if (resolveProduct && bluetooth) SGRAppleProductsSelect(device.portName, device.UID, epoch, visible);
    else SGRAppleProductsStop();
    BOOL local = [port isEqual:AVAudioSessionPortBuiltInSpeaker] || [port isEqual:AVAudioSessionPortBuiltInReceiver];
    ProductSource quickSource = PortSource;
    NSString *specific = resolveProduct || terminal ? quickProduct(device, &quickSource) : nil;
    if (!resolveProduct || epoch != sg_sheetSymbolEpoch || !sg_portSymbol || !currentUID ||
        ![sg_portID isEqual:currentUID] || quickSource > sg_portSource ||
        ((sg_portSource == BLESource || sg_portSource == StoredSource) &&
         (quickSource != sg_portSource || ![specific isEqual:sg_portSymbol])) ||
        [sg_portSymbol isEqual:kConnectSymbol]) {
        sg_portSource = quickSource;
        sg_portSymbol = specific ?: (resolveProduct && holdFirstSight(device) ? kConnectSymbol : portSymbol(port));
    }
    sg_portID = [currentUID copy];
    publishSymbol(elsewhere ? nil : sheetProduct(), port, epoch);
    SGRPlayerRefreshConnect();
    if (!resolveProduct || !visible || local) return;
    Class controller = NSClassFromString(@"MPAVRoutingController");
    SEL get = NSSelectorFromString(@"getActiveRouteWithCompletion:");
    if (![controller respondsToSelector:get]) return;
    void (^reply)(id) = ^(id route) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if (atomic_load(&sg_backgrounded) || !SGEnabled(SGRKeyPlayerMusicIcons)) return;
            NSString *name;
            ProductSource source = PortSource;
            BOOL split = askFlag(route, @"isSplitRoute");
            if (split || askFlag(route, @"isDeviceSpeakerRoute")) {
                source = RouteKindSource;
                name = split ? @"person.2.fill" : portSymbol(port);
            }
            else if (carPlayPort(port)) name = portSymbol(port);
            else name = deviceSymbol(route, device, &source);
            NSString *line = [NSString stringWithFormat:@"%@ %@ product %@ -> %@ from %lu", NSStringFromClass([route class]),
                              port, sendTo(route, @"productIdentifier", nil), name, (unsigned long)source];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!routeActive() || generation != sg_routeGeneration || SGRConnectIsPlayingRemotely() ||
                    epoch != SGRAppleProductsEpoch() || (!sg_routeOwner.window && !sg_sheet)) return;
                if (sg_portSource == RouteKindSource ? !route : (currentUID && source < sg_portSource)) return;
                if (source == RouteKindSource && !split && bluetoothPort(port)) return;
                if (source == PortSource && holdFirstSight(device)) return;
                static NSString *logged;
                if (![logged isEqual:line]) SGLog(@"redesign player: route %@", logged = line);
                sg_portSymbol = [name copy];
                sg_portSource = source;
                publishSymbol(sheetProduct(), port, epoch);
                SGRPlayerRefreshConnect();
            });
        });
    };
    ((void (*)(id, SEL, id))objc_msgSend)(controller, get, reply);
}

void SGRPlayerWatchProduct(UIViewController *sheet, BOOL visible) {
    if (visible) { sg_sheet = sheet; requestRoute(YES); }
    else if (sg_sheet == sheet) {
        sg_sheet = nil;
        if (!sg_routeOwner.window) stopHiddenProducts(SGRAppleProductsEpoch());
    }
}

static void updateRemote(void) {
    if (!routeActive()) return;
    NSString *remote = remoteSymbol(SGRRemoteConnectEntity());
    if (remote != sg_remoteSymbol && ![remote isEqual:sg_remoteSymbol]) requestRoute(YES);
}

void SGRPlayerMusicIconsChanged(void) {
    if (!SGRedesignedUI()) return;
    SGRAppleProductsInvalidate();
    requestRoute(YES);
}

static void routeWindowChanged(SGRGlyphButton *button) {
    if (button.window) {
        if (!sg_routeButtons) sg_routeButtons = NSHashTable.weakObjectsHashTable;
        [sg_routeButtons addObject:button];
        sg_routeOwner = button;
    } else {
        [sg_routeButtons removeObject:button];
        if (button != sg_routeOwner) return;
        sg_routeOwner = sg_routeButtons.anyObject;
    }
    NSUInteger generation = ++sg_routeGeneration;
    if (!sg_routeOwner.window && !sg_sheet) stopHiddenProducts(SGRAppleProductsEpoch());
    else dispatch_async(dispatch_get_main_queue(), ^{
        if (generation == sg_routeGeneration) requestRoute(YES);
    });
}

#import "Redesigned/Player/PlayerFooterConnect.inc"

static void tintQueueStandIn(SPTEncoreIconView *icon) {
    SGRGlyphView *glyph = shownStandIn(icon);
    if (!glyph) return;
    UIColor *active = objc_getAssociatedObject(icon, &kQueueActiveColorKey);
    setStandInInk(glyph, [UIImage systemImageNamed:glyph.symbol withConfiguration:glyph.preferredSymbolConfiguration], icon.isActive ? active : nil);
}

static void standInForQueue(SPTEncoreIconView *icon) {
    if (![icon isKindOfClass:%c(SPTEncoreIconView)]) return;
    BOOL on = SGEnabled(SGRKeyPlayerMusicIcons);
    SGRGlyphView *shown = shownStandIn(icon);
    if (on == (shown != nil)) return;
    UIColor *color, *active;
    if (on) {
        color = icon.foregroundColor;
        active = icon.activeForegroundColor;
        standIn(icon, kQueueSymbol);
    } else {
        color = objc_getAssociatedObject(icon, &kQueueRestColorKey);
        active = objc_getAssociatedObject(icon, &kQueueActiveColorKey);
        [shown removeFromSuperview];
    }
    icon.foregroundColor = color;
    icon.activeForegroundColor = active;
    tintQueueStandIn(icon);
}

%hook SPTEncoreIconView
- (void)setForegroundColor:(UIColor *)color {
    BOOL ours = shownStandIn(self) != nil;
    if (ours) objc_setAssociatedObject(self, &kQueueRestColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig(ours ? UIColor.clearColor : color);
}
- (void)setActiveForegroundColor:(UIColor *)color {
    BOOL ours = shownStandIn(self) != nil;
    if (ours) objc_setAssociatedObject(self, &kQueueActiveColorKey, color, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    %orig(ours ? UIColor.clearColor : color);
    if (ours) tintQueueStandIn(self);
}
- (void)setIsActive:(BOOL)active {
    %orig;
    tintQueueStandIn(self);
}
%end

#import "Redesigned/Player/PlayerFooterRow.inc"

#pragma mark - lower down

@interface SGRFooterReach : UIView
@property (nonatomic, weak) UIView *row;
@end

@implementation SGRFooterReach
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *row = self.row;
    if (![self pointInside:point withEvent:event] || !row.window || row.alpha < 0.01 || row.hidden) return nil;
    UIView *hit = [row hitTest:[row convertPoint:point fromView:self] withEvent:event];
    return hit == row ? nil : hit;
}
@end

static UIViewController *unitOf(UIView *view) {
    UIResponder *next = view.nextResponder;
    return [next isKindOfClass:UIViewController.class] && ((UIViewController *)next).viewIfLoaded == view ? (UIViewController *)next : nil;
}

static UIView *rowAbove(UIView *row) {
    UIView *best = nil;
    CGFloat top = row.center.y - row.bounds.size.height / 2, bestBottom = -CGFLOAT_MAX;
    for (UIView *sibling in row.superview.subviews) {
        if (sibling == row || sibling.hidden || sibling.alpha < 0.01 || sibling.bounds.size.height < 1) continue;
        CGFloat bottom = sibling.center.y + sibling.bounds.size.height / 2;
        if (bottom <= top + 1 && bottom > bestBottom) {
            best = sibling;
            bestBottom = bottom;
        }
    }
    return best;
}

void SGRPlayerLowerRow(UIView *row) {
    UIView *stack = row.superview, *player = stack.superview;
    UIWindow *window = row.window;
    if (![stack isKindOfClass:UIStackView.class] || !player || !window) return;
    CGFloat middle = [stack convertPoint:row.center toView:player].y;
    CGFloat height = player.bounds.size.height;
    CGFloat target = height - MAX(window.safeAreaInsets.bottom + kRowAboveSafeArea, kRowMinBottom);
    CGFloat move = MAX(0, round(target - middle));
    CGAffineTransform down = CGAffineTransformMakeTranslation(0, move);
    if (!CGAffineTransformEqualToTransform(row.transform, down)) row.transform = down;

    UIView *above = rowAbove(row);
    BOOL controls = [NSStringFromClass(unitOf(above).class) containsString:@"PlaybackControlsElementsUnit"];
    BOOL volume = SGRPlayerVolumeOn() && controls;
    CGFloat share = volume ? 0 : kControlsShare, lift = volume ? kVolumeLift : 0;
    CGAffineTransform follow = CGAffineTransformMakeTranslation(0, controls ? round(move * share) - lift : 0);
    if (above && controls && !CGAffineTransformEqualToTransform(above.transform, follow)) above.transform = follow;
    SGRPlayerPaintCover(stack);
    if (volume && !SGRPlayerPlaceVolume(stack, above, row, kVolumeMargin)) {
        share = kControlsShare;
        follow = CGAffineTransformMakeTranslation(0, round(move * share));
        if (!CGAffineTransformEqualToTransform(above.transform, follow)) above.transform = follow;
    } else if (!volume) {
        SGRPlayerPlaceVolume(stack, nil, row, kVolumeMargin);
    }

    SGRFooterReach *reach = objc_getAssociatedObject(row, &kReachKey);
    if (!reach) {
        reach = [SGRFooterReach new];
        reach.row = row;
        objc_setAssociatedObject(row, &kReachKey, reach, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (reach.superview != player) [player addSubview:reach];
    CGRect stackFrame = [stack convertRect:stack.bounds toView:player];
    CGRect drawn = [row convertRect:row.bounds toView:player];
    CGFloat from = CGRectGetMaxY(stackFrame);
    CGRect band = CGRectMake(CGRectGetMinX(drawn), from, drawn.size.width, MAX(0, CGRectGetMaxY(drawn) - from));
    if (!CGRectEqualToRect(reach.frame, band)) reach.frame = band;

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SGLog(@"redesign player: footer row from %.0f to %.0f of %.0f (safe area %.0f), controls %@ %.0f, volume %@", middle, middle + move, height,
              window.safeAreaInsets.bottom, controls ? @"follow" : @"stay", controls ? round(move * share) : 0, SGRPlayerVolumeOn() ? @"on" : @"off");
    });
}

static void placeQueueGlyph(UIView *host, UIView *spotifyQueue, CGPoint center) {
    if (!sg_queueStoodIn) sg_queueStoodIn = [NSHashTable weakObjectsHashTable];
    BOOL ours = SGRPlayerQueueStyle() == SGRPlayerQueueStyleMusic;
    if (!ours) {
        for (UIView *view in sg_queueStoodIn) {
            view.alpha = 1;
            view.userInteractionEnabled = YES;
            view.accessibilityElementsHidden = NO;
        }
        [sg_queueStoodIn removeAllObjects];
    }
    if (!ours && spotifyQueue) {
        SGRGlyphButton *glyph = objc_getAssociatedObject(host, &kQueueGlyphKey);
        [glyph removeFromSuperview];
        return;
    }
    SGRGlyphButton *glyph = SGRPlayerQueueGlyphIn(host, NO);
    glyph.center = center;
    if (ours && spotifyQueue) {
        SGRVanish(spotifyQueue);
        [sg_queueStoodIn addObject:spotifyQueue];
    }
}

%hook _TtC20NowPlaying_ModesImpl18FooterElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *host = ((UIViewController *)self).viewIfLoaded;
    if (!host) return;
    sg_footerHost = host;
    SGRPlayerWatchLook(host);
    UIStackView *row = (UIStackView *)SGFindRemembered(host, &kRowKey, ^BOOL(UIView *v) { return SGIsRow(v); });
    [row layoutIfNeeded];
    CGFloat width = host.bounds.size.width, middleY = CGRectGetMidY(host.bounds);
    BOOL rtl = host.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;

    UIView *share = SGRFindByIdentifier(host, @"ShareButtonNowPlayingView", &kShareKey);
    SGRVanish(share);
    SGRVanish(arrangedAround(share, host));
    UIView *trimmer = SGRFindByIdentifier(host, @"nowplaying-npv-media-trimmer-navigation-button", &kTrimmerKey);
    SGRVanish(trimmer);
    SGRVanish(arrangedAround(trimmer, host));
    UIView *sharedBy = sharedBySlot(self, row) ?: SGRFindByIdentifier(host, @"Components.UI.SharedByChip", &kSharedByKey);
    SGRVanish(sharedBy);
    if (sharedBy.superview != row) SGRVanish(arrangedAround(sharedBy, host));

    UIView *queue = SGRFindByIdentifier(host, @"QueueButtonNowPlaying", &kQueueKey);
    CGPoint queueMiddle = CGPointMake(CGRectGetMidX(queue.bounds), CGRectGetMidY(queue.bounds));
    CGFloat rowY = queue.window ? round([queue convertPoint:queueMiddle toView:host].y) : middleY;
    SGRGlyphButton *lyrics = SGRPlayerLyricsGlyphIn(host);
    lyrics.bounds = CGRectMake(0, 0, kFooterPlatter, kFooterPlatter);
    lyrics.center = CGPointMake(round(width * (rtl ? kTrailing : kLeading)), rowY);
    SGRPlayerLyricsChanged();

    UIView *connect = SGRFindByIdentifier(host, @"Components.ConnectButtonOutputSwitcher", &kConnectKey);
    UIView *glyph = SGRPlayerConnectGlyphIn(host, connect);
    CGFloat connectFrom = glyph ? moveTo(arrangedAround(connect, host), glyph, CGPointMake(CGRectGetMidX(glyph.bounds), CGRectGetMidY(glyph.bounds)), host, round(width * kMiddle)) : -1;

    UIView *queueIcon = SGRFindByIdentifier(queue, @"Encore.IconView", &kQueueIconKey);
    standInForQueue((SPTEncoreIconView *)queueIcon);
    CGFloat queueX = round(width * (rtl ? kLeading : kTrailing));
    CGFloat queueFrom = moveTo(arrangedAround(queue, host), queue, queueMiddle, host, queueX);
    placeQueueGlyph(host, arrangedAround(queue, host), CGPointMake(queueX, rowY));

    SGRPlayerLowerRow(host);
    SGRPlayerCoverConnect(arrangedAround(connect, host), glyph);

    if (connect && glyph) SGRPressGlyph(connect, glyph, host, kFooterPlatter, SGRPressScale);
    UIView *queueGlyph = queueIcon ?: connectGlyphIn(queue);
    if (queue) SGRPressGlyph(queue, queueGlyph ?: queue, host, kFooterPlatter, queueGlyph ? SGRPressScale : 0);

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SGLog(@"redesign player: footer lyrics at %.0f,%.0f (unit middle %.0f), connect %.0f (%@) to %.0f, queue %.0f to %.0f, share %@", lyrics.center.x, lyrics.center.y, middleY,
              connectFrom, glyph ? @"glyph" : @"button", round(width * kMiddle), queueFrom, queueX, share ? @"gone" : @"not found");
    });
}
%end

%hook _TtC21NowPlaying_ScrollImpl27NPVBackgroundViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    sg_playerIsVisible = YES;
    updatePlayerIdleTimer();
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    sg_playerIsVisible = YES;
    updatePlayerIdleTimer();
}

- (void)viewWillDisappear:(BOOL)animated {
    %orig;
    sg_playerIsVisible = NO;
    updatePlayerIdleTimer();
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC20NowPlaying_ModesImpl18FooterElementsUnit",
                       @"SPTEncoreIconView",
                       @"_TtC21NowPlaying_ScrollImpl27NPVBackgroundViewController"]);
    sg_footerStateWatcher = [SGRFooterStateWatcher new];
    SGAddPlayerStateObserver(sg_footerStateWatcher);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:SGRConnectEntityChanged object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (!routeNotificationActive()) return;
        if (NSThread.isMainThread) requestRoute(YES);
        else dispatch_async(dispatch_get_main_queue(), ^{ requestRoute(YES); });
    }];
    [center addObserverForName:SGRAppleProductChangedNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (!routeNotificationActive()) return;
        requestRoute(YES);
    }];
    [center addObserverForName:SGRAppleProductResetNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        if (!routeNotificationActive()) return;
        if (sg_routeOwner.window || sg_sheet) requestRoute(YES);
    }];
    for (NSString *name in @[UIApplicationWillResignActiveNotification, UIApplicationDidEnterBackgroundNotification]) {
        [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            atomic_store(&sg_routeActive, NO);
            if (atomic_exchange(&sg_backgrounded, YES)) return;
            void (^stop)(void) = ^{
                ++sg_routeGeneration;
                ++sg_holdTicket;
                SGRAppleProductsInvalidate();
                SGRAppleProductsStop();
            };
            if (NSThread.isMainThread) stop();
            else dispatch_async(dispatch_get_main_queue(), stop);
        }];
    }
    [center addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        if (!atomic_load(&sg_backgrounded)) return;
        for (SGRGlyphButton *button in sg_routeButtons.allObjects) [button.superview setNeedsLayout];
    }];
    for (NSString *name in @[AVAudioSessionRouteChangeNotification, SGPlayerPlaybackLocationDidChangeNotification,
                             UIApplicationDidBecomeActiveNotification, @"MPAVRoutingControllerActiveSystemRouteDidChangeNotification",
                             NSUserDefaultsDidChangeNotification]) {
        [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            BOOL foreground = [note.name isEqual:UIApplicationDidBecomeActiveNotification];
            if (foreground) {
                atomic_store(&sg_backgrounded, NO);
                if (NSThread.isMainThread) routeActive();
                else atomic_store(&sg_routeActive, YES);
            } else if (![note.name isEqual:NSUserDefaultsDidChangeNotification]) {
                if (!routeNotificationActive()) return;
                BOOL unchanged = NO;
                if ([note.name isEqual:AVAudioSessionRouteChangeNotification] &&
                    [note.userInfo[AVAudioSessionRouteChangeReasonKey] unsignedIntegerValue] == AVAudioSessionRouteChangeReasonRouteConfigurationChange) {
                    AVAudioSessionRouteDescription *previous = note.userInfo[AVAudioSessionRouteChangePreviousRouteKey];
                    AVAudioSessionPortDescription *before = previous.outputs.firstObject;
                    AVAudioSessionPortDescription *now = AVAudioSession.sharedInstance.currentRoute.outputs.firstObject;
                    unchanged = before.portType.length && [before.portType isEqual:now.portType] &&
                                before.UID.length && [before.UID isEqual:now.UID];
                }
                if (!unchanged) SGRAppleProductsInvalidate();
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                updatePlayerIdleTimer();
                if (foreground) {
                    refreshFooter();
                    for (SGRGlyphButton *button in sg_routeButtons.allObjects) [button.superview setNeedsLayout];
                }
                if ([note.name isEqual:NSUserDefaultsDidChangeNotification]) return;
                if (!foreground || sg_routeOwner.window || sg_sheet) requestRoute(YES);
                else if (sg_connectDrawDeferred) SGRPlayerRefreshConnect();
            });
        }];
    }
}
