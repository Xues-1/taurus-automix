#import <TargetConditionals.h>
#if defined(SG_MEDIA_CLOCK) && TARGET_OS_SIMULATOR && !defined(SG_WALL_CLOCK)
#define SG_WALL_CLOCK SGHarnessWallTime
#endif
#import "Shared/SGMediaClock.h"
#import <os/lock.h>

#import <UIKit/UIKit.h>
// Phase 2 stubs until Phase 3 ports SGAlbumCovers.
static inline NSURL *SGAlbumCoverStillURL(NSString *album) { return nil; }
static inline void SGAlbumCoverMarkOwnedImageView(UIView *view) {}
#ifdef SG_WALL_CLOCK
extern CFAbsoluteTime SG_WALL_CLOCK(void);
#else
#define SG_WALL_CLOCK CFAbsoluteTimeGetCurrent
#endif
// PlayerMix.h says what this is for.
//
// The facts are read again on their notification and on every player report (reconcile). The last facts with known
// times are kept: when their next song starts playing as their song reaches its window (a skip there is no blend),
// that blend's incoming window is the new song's until playback passes it.
//
// The bands: views of the mod's at the back of Spotify's slider, behind its track and knob, each a flat segment of
// the track's own thickness in a faint white, so they lighten the unplayed bar and never show over the played part.
// Only an end that is the bar's own end is rounded, as the bar's cap is. A time of the song sits where the knob's
// center is at that time, the bar's own ends standing for the start and the end. Spotify keeps three such sliders in
// the tree at once (the full player's, the now playing bar's and the sticky header's, the last two hidden while the
// player shows), so each slider has its own pair, put into it once and never moved, and a hidden slider does nothing.
// A pair is placed again only when the facts, the options, the song's length, its slider's bounds or its track
// (thicker while scrubbed) changed, and placing it sets frames only, which lays out nothing again.
//
// A stationary lease blends the rendered outgoing cover into the prefetched next cover using the playing song's
// clock. Opaque incoming artwork stays until the expected page settles or the handback deadline expires.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/AutoMix/AutoMixPreview.h"
#import "Shared/LocalFiles/LocalFiles.h"
#import "Player.h"
#import "PlayerMix.h"

// UID is an NSString on SPTPlayerTrack (Spotify 9.1.90); older builds without it keep nil (SGTransitionFacts.m).
@interface SPTPlayerTrack (SGRMixIdentity)
@property (nonatomic, readonly) NSString *UID;
@end

static BOOL sg_progressOn, sg_queueOn, sg_artworkOn;

static void readOptions(void) {
    sg_progressOn = SGFlag(SGKeyAutoMixShowProgress, NO);
    sg_queueOn = SGFlag(SGKeyAutoMixShowQueue, NO);
    sg_artworkOn = SGFlag(SGKeyAutoMixArtwork, NO);
}

BOOL SGRMixShowsQueue(void) {
    return sg_queueOn;
}

NSString *SGRPlayerTrackUID(SPTPlayerTrack *track) {
    id value = [track respondsToSelector:@selector(UID)] ? track.UID : nil;
    return [value isKindOfClass:NSString.class] && [value length] ? value : nil;
}

static BOOL compatibleUID(NSString *a, NSString *b) {
    return !a.length || !b.length || [a isEqual:b];
}

BOOL SGRMixTrackIs(SPTPlayerTrack *track, NSString *uri, NSString *uid) {
    static Class trackClass;
    if (!trackClass) trackClass = NSClassFromString(@"SPTPlayerTrack");
    if (!uri || ![track isKindOfClass:trackClass] || ![SGURIString(track.URI) isEqualToString:uri]) return NO;
    return compatibleUID(SGRPlayerTrackUID(track), uid);
}

// Where playback is in the song now, read as the lyrics read it (Shared/Lyrics/KaraokeSource.x).
static double positionOf(SPTPlayerState *state) {
    return state.isPaused ? state.positionAsOfTimestamp : state.position;
}

#pragma mark - the facts

// A next song that starts this far before its blend's outgoing window was skipped to, not blended into.
static const NSTimeInterval kArrivalSlack = 1;

static SGTransitionFacts *sg_facts;     // as last read
static SGTransitionFacts *sg_arrived;   // a blend with known times whose next song is playing, until it passes its window
static SPTPlayerState *sg_fromReport;   // the last report of sg_facts' song, for where it stood when the next one came
static NSUInteger sg_generation;        // advances with every change the bands draw from
static NSHashTable<UISlider *> *sg_sliders;  // every progress slider laid out, weakly

@class SGRMixStage;
static SGRMixStage *sg_mixStage;
typedef struct {
    uint64_t epoch, sequence;
    BOOL positionValid, durationValid;
    double position, mediaTime, rate, duration, restartBefore;
} SGRCommandClock;

typedef struct {
    uint64_t epoch, serial, watermark;
    double issueMediaTime, issueWallTime, target, rate, restartBefore;
    BOOL restartable, delivered;
    uint64_t evidenceSequence;
    double evidenceWallTime, evidencePosition;
} SGRCommandIntent;

static os_unfair_lock sg_clockLock = OS_UNFAIR_LOCK_INIT;
static SGRCommandClock sg_clock = {.restartBefore = NAN};
static SGRCommandIntent sg_latest;
static NSString *sg_playURI, *sg_playUID;
static NSDate *sg_reportTime;
static double sg_reportPosition;
static void stageFollows(void);
static double sg_latestReportWall = -INFINITY;
static SPTPlayerState *sg_acceptedState;
static void acceptStageReport(void);
static void occurrenceChanged(uint64_t epoch);
static BOOL stateHolds(SPTPlayerState *state);

static BOOL playing(NSString *uri, NSString *uid) {
    return uri && [uri isEqual:sg_playURI] && compatibleUID(uid, sg_playUID);
}

static BOOL sameTransitionFacts(SGTransitionFacts *a, SGTransitionFacts *b) {
    if (a == b) return YES;
    return a && b && [a.fromURI isEqual:b.fromURI] && [a.toURI isEqual:b.toURI] &&
        (a.fromUID == b.fromUID || [a.fromUID isEqual:b.fromUID]) && (a.toUID == b.toUID || [a.toUID isEqual:b.toUID]) &&
        a.kind == b.kind && a.timesKnown == b.timesKnown && a.outStart == b.outStart && a.outEnd == b.outEnd &&
        a.inStart == b.inStart && a.inEnd == b.inEnd;
}

// Where the song of the last report stood at `state`'s time.
static double fromPositionAt(SPTPlayerState *state) {
    SPTPlayerState *last = sg_fromReport;
    double elapsed = last.isPaused ? 0 : [state.timestamp timeIntervalSinceDate:last.timestamp] * last.playbackSpeed;
    return last.positionAsOfTimestamp + elapsed;
}

static void layOutSliders(void) {
    for (UISlider *slider in sg_sliders.allObjects) [slider setNeedsLayout];
}

static void bandsChanged(void) {
    sg_generation++;
    layOutSliders();
}

static void reconcile(BOOL report) {
    SPTPlayerState *state = SGPlayerState();
    double wall = state.timestamp ? state.timestamp.timeIntervalSinceReferenceDate : NAN;
    NSString *uri = SGURIString(state.track.URI), *uid = SGRPlayerTrackUID(state.track);
    BOOL differentURI = !(uri == sg_playURI || [uri isEqual:sg_playURI]);
    BOOL changedOccurrence = differentURI || !compatibleUID(uid, sg_playUID);
    sg_acceptedState = state;
    if (changedOccurrence) {
        sg_playURI = uri.copy;
        sg_playUID = uid.copy;
        sg_reportTime = nil;
        sg_latestReportWall = -INFINITY;
    } else if (!sg_playUID && uid) sg_playUID = uid.copy;
    BOOL distinct = report && state && (![state.timestamp isEqual:sg_reportTime] || state.positionAsOfTimestamp != sg_reportPosition);
    BOOL rollback = distinct && isfinite(wall) && isfinite(sg_latestReportWall) && wall < sg_latestReportWall;
    BOOL fresh = distinct && isfinite(wall) && wall > sg_latestReportWall;
    if (distinct) {
        if (isfinite(wall)) sg_latestReportWall = wall;
        sg_reportTime = state.timestamp;
        sg_reportPosition = state.positionAsOfTimestamp;
    }
    double duration = state.duration, speed = state.playbackSpeed;
    double rate = !state || stateHolds(state) || speed <= 0 ? 0 : speed;
    double position = positionOf(state), media = SG_MEDIA_CLOCK();
    BOOL validDuration = state && isfinite(duration) && duration > 0;
    os_unfair_lock_lock(&sg_clockLock);
    if (changedOccurrence) {
        ++sg_clock.epoch;
        sg_clock.positionValid = sg_clock.durationValid = NO;
        sg_clock.restartBefore = NAN;
    }
    uint64_t epoch = sg_clock.epoch;
    BOOL currentIntent = sg_latest.serial && sg_latest.epoch == epoch;
    if (rollback && currentIntent) {
        sg_latest.restartable = NO;
        sg_latest.evidenceSequence = 0;
    }
    if (changedOccurrence || report || rate != sg_clock.rate || validDuration != sg_clock.durationValid ||
        (validDuration && duration != sg_clock.duration)) {
        sg_clock.durationValid = validDuration;
        if (validDuration) sg_clock.duration = duration;
        sg_clock.position = position;
        sg_clock.mediaTime = media;
        sg_clock.rate = rate;
        if (changedOccurrence || report)
            sg_clock.positionValid = state && isfinite(rate) && isfinite(position) && position >= 0;
    }
    if (distinct) ++sg_clock.sequence;
    if (currentIntent && sg_latest.restartable && !sg_latest.evidenceSequence &&
        sg_clock.sequence > sg_latest.watermark && fresh && wall > sg_latest.issueWallTime) {
        // Spotify transports seek targets in milliseconds.
        const double epsilon = 0.001;
        double allowance = rate > 0 && isfinite(sg_latest.rate) ? MAX(0., wall - sg_latest.issueWallTime) * sg_latest.rate : 0;
        if (sg_reportPosition >= sg_latest.target - epsilon && sg_reportPosition <= sg_latest.target + allowance + epsilon &&
            sg_reportPosition < sg_latest.restartBefore) {
            sg_latest.evidenceSequence = sg_clock.sequence;
            sg_latest.evidenceWallTime = wall;
            sg_latest.evidencePosition = sg_reportPosition;
        }
    }
    os_unfair_lock_unlock(&sg_clockLock);
    if (changedOccurrence) occurrenceChanged(epoch);
    SGTransitionFacts *now = SGAutoMixCurrentTransition();
    BOOL changed = NO;
    if ((!now || playing(now.fromURI, now.fromUID)) && !sameTransitionFacts(now, sg_facts)) {
        SGTransitionFacts *before = sg_facts;
        if (before.timesKnown && before.inEnd > before.inStart && SGRMixTrackIs(state.track, before.toURI, before.toUID)
            && sg_fromReport && fromPositionAt(state) >= before.outStart - kArrivalSlack) {
            sg_arrived = before;
        }
        sg_facts = now;
        sg_fromReport = nil;
        changed = YES;
    }
    if (sg_facts && SGRMixTrackIs(state.track, sg_facts.fromURI, sg_facts.fromUID)) sg_fromReport = state;
    if (sg_arrived && (!SGRMixTrackIs(state.track, sg_arrived.toURI, sg_arrived.toUID) || positionOf(state) >= sg_arrived.inEnd)) {
        sg_arrived = nil;
        changed = YES;
    }
    if (changed) bandsChanged();
    if (distinct) acceptStageReport();
    stageFollows();
}

#pragma mark - the bands

static const CGFloat kBandWhiteAlpha = 0.2;

@interface SGRMixBand : UIView
@end
@implementation SGRMixBand
@end

static SGRMixBand *makeBand(void) {
    SGRMixBand *band = [SGRMixBand new];
    band.userInteractionEnabled = NO;
    band.isAccessibilityElement = NO;
    band.backgroundColor = [UIColor colorWithWhite:1 alpha:kBandWhiteAlpha];
    return band;
}

// One slider's pair, in it from when it is made, and what it was last placed by.
@interface SGRMixBands : NSObject
@property (nonatomic, readonly) SGRMixBand *outgoing, *incoming;
@property (nonatomic) BOOL placed;
@property (nonatomic) BOOL reversed;
@property (nonatomic) CGRect track;
@property (nonatomic) CGFloat start, end;
@property (nonatomic) double duration;
@property (nonatomic) NSUInteger generation;
@end

@implementation SGRMixBands
- (instancetype)initIn:(UISlider *)slider {
    if (!(self = [super init])) return nil;
    _outgoing = makeBand();
    _incoming = makeBand();
    _outgoing.hidden = YES;
    _incoming.hidden = YES;
    [slider insertSubview:_outgoing atIndex:0];
    [slider insertSubview:_incoming atIndex:0];
    return self;
}

- (void)hide {
    _outgoing.hidden = YES;
    _incoming.hidden = YES;
    _placed = NO;
}
@end

static char kBandsKey;

static SGRMixBands *bandsOf(UISlider *slider) {
    return objc_getAssociatedObject(slider, &kBandsKey);
}

void SGRPlayerInsertRestingRail(UISlider *slider, UIView *rail) {
    // SponsorBlock mounts above the episode bar, or at index zero without one.
    Class marks = NSClassFromString(@"SGSponsorBlockMarks"), episode = NSClassFromString(@"_TtCO17NowPlaying_ECMKit11ProgressBar9AudioView");
    for (UIView *view in slider.subviews.reverseObjectEnumerator) {
        if ([view isKindOfClass:SGRMixBand.class] || [view isKindOfClass:marks] || [view isKindOfClass:episode]) {
            [slider insertSubview:rail aboveSubview:view];
            return;
        }
    }
    [slider insertSubview:rail atIndex:0];
}

// Hidden itself or under a hidden view, as Spotify keeps the sliders not shown (alpha is not asked: a faded player
// comes back by its alpha without laying its slider out again).
static BOOL hiddenUp(UIView *view) {
    for (UIView *v = view; v; v = v.superview) {
        if (v.hidden) return YES;
    }
    return NO;
}

static CGFloat thumbCentre(UISlider *slider, CGRect bounds, CGRect track, float value) {
    return CGRectGetMidX([slider thumbRectForBounds:bounds trackRect:track value:value]);
}

// The x of `seconds` into a song `duration` long.
static CGFloat barX(CGFloat start, CGFloat end, CGRect track, BOOL reversed, double seconds, double duration) {
    double share = seconds / duration;
    if (share <= 0) return reversed ? CGRectGetMaxX(track) : CGRectGetMinX(track);
    if (share >= 1) return reversed ? CGRectGetMinX(track) : CGRectGetMaxX(track);
    return start + share * (end - start);
}

// The band over `from` to `to` seconds of the song, at the back of its slider; hidden for a window that is not one.
static void placeBand(SGRMixBand *band, CGFloat minimum, CGFloat maximum, CGRect track, BOOL reversed, double from, double to, double duration) {
    if (!(duration > 0 && to > from)) {
        band.hidden = YES;
        return;
    }
    CGFloat start = barX(minimum, maximum, track, reversed, MAX(0, from), duration), end = barX(minimum, maximum, track, reversed, MIN(duration, to), duration);
    band.frame = CGRectMake(reversed ? end : start, CGRectGetMinY(track), reversed ? start - end : end - start, track.size.height);
    CACornerMask caps = 0;
    CACornerMask left = kCALayerMinXMinYCorner | kCALayerMinXMaxYCorner, right = kCALayerMaxXMinYCorner | kCALayerMaxXMaxYCorner;
    if (from <= 0) caps |= reversed ? right : left;
    if (to >= duration) caps |= reversed ? left : right;
    band.layer.maskedCorners = caps;
    band.layer.cornerRadius = caps ? track.size.height / 2 : 0;
    band.hidden = NO;
}

void SGRPlayerMixSliderLaidOut(UISlider *slider, BOOL fullPlayer) {
    [sg_sliders addObject:slider];
    SGRMixBands *bands = bandsOf(slider);
    if (!sg_progressOn || !slider.window || hiddenUp(slider)) {
        [bands hide];
        return;
    }
    SPTPlayerState *state = sg_acceptedState;
    SGTransitionFacts *facts = sg_facts, *arrived = sg_arrived;
    BOOL outgoing = facts.timesKnown && SGRMixTrackIs(state.track, facts.fromURI, facts.fromUID);
    // A slider gets its pair once there is a window to show.
    if (!bands && !outgoing && !arrived) return;
    CGRect bounds = slider.bounds, track = [slider trackRectForBounds:bounds];
    double duration = state.duration;
    CGFloat start = thumbCentre(slider, bounds, track, slider.minimumValue), end = thumbCentre(slider, bounds, track, slider.maximumValue);
    BOOL reversed = fullPlayer && start > end;
    if (bands.placed && bands.generation == sg_generation && bands.duration == duration && bands.start == start && bands.end == end && bands.reversed == reversed
        && CGRectEqualToRect(bands.track, track)) return;
    if (!bands) {
        bands = [[SGRMixBands alloc] initIn:slider];
        objc_setAssociatedObject(slider, &kBandsKey, bands, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    bands.placed = YES;
    bands.generation = sg_generation;
    bands.duration = duration;
    bands.start = start;
    bands.end = end;
    bands.track = track;
    bands.reversed = reversed;
    placeBand(bands.outgoing, start, end, track, reversed, outgoing ? facts.outStart : 0, outgoing ? facts.outEnd : 0, duration);
    placeBand(bands.incoming, start, end, track, reversed, arrived.inStart, arrived.inEnd, duration);
}

#pragma mark - the stage's view

// The two covers' cross-dissolve: both whole, in the cover's place, the stage's rounded shape their only clip, so no
// edge of either crosses the other.
@interface SGRMixStageView : UIView
- (void)setIncomingImage:(UIImage *)image;
@end

@implementation SGRMixStageView {
    UIView *_outgoing;
    UIImageView *_incoming;
}

- (instancetype)initWithOutgoing:(UIView *)outgoing incoming:(UIImage *)incoming {
    if (!(self = [super initWithFrame:CGRectZero])) return nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    self.clipsToBounds = YES;
    self.layer.cornerRadius = SGRRadiusArtwork;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    _outgoing = outgoing;
    _incoming = [[UIImageView alloc] initWithImage:incoming];
    SGAlbumCoverMarkOwnedImageView(_incoming);
    _incoming.contentMode = UIViewContentModeScaleAspectFill;
    _incoming.clipsToBounds = YES;
    [self addSubview:_outgoing];
    [self addSubview:_incoming];
    return self;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    _outgoing.frame = self.bounds;
    _incoming.frame = self.bounds;
}

// `progress` 0 is the outgoing cover alone, 1 the incoming one.
- (void)setOutgoingImage:(UIImage *)image {
    if ([_outgoing isKindOfClass:UIImageView.class]) { ((UIImageView *)_outgoing).image = image; return; }
    UIImageView *replacement = [[UIImageView alloc] initWithImage:image];
    SGAlbumCoverMarkOwnedImageView(replacement);
    replacement.contentMode = UIViewContentModeScaleAspectFill;
    replacement.clipsToBounds = YES;
    replacement.frame = _outgoing.frame;
    replacement.alpha = _outgoing.alpha;
    [self insertSubview:replacement belowSubview:_incoming];
    [_outgoing removeFromSuperview];
    _outgoing = replacement;
}
- (void)setIncomingImage:(UIImage *)image { _incoming.image = image; }

- (void)show:(CGFloat)progress {
    CGFloat eased = progress * progress * (3 - 2 * progress);
    _incoming.alpha = eased;
}

@end

#pragma mark - a track's cover

NSArray<NSURL *> *SGRPlayerNativeCoverURLs(SPTPlayerTrack *track) {
    NSDictionary *metadata = [track respondsToSelector:@selector(metadata)] ? track.metadata : nil;
    if (![metadata isKindOfClass:NSDictionary.class]) return @[];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSString *field in @[@"image_xlarge_url", @"image_large_url", @"image_url"]) {
        id value = metadata[field];
        if (![value isKindOfClass:NSString.class] || ![value length]) continue;
        NSString *local = SGLocalFileCoverInURL(value);
        NSURL *url = nil;
        if (local) url = [NSURL fileURLWithPath:local];
        else if ([value hasPrefix:@"https://"]) url = [NSURL URLWithString:value];
        else if ([value hasPrefix:@"spotify:image:"]) url = [NSURL URLWithString:[@"https://i.scdn.co/image/" stringByAppendingString:[value substringFromIndex:14]]];
        if (url) [urls addObject:url];
    }
    return urls;
}

static NSURL *SGRPlayerNativeCoverURL(SPTPlayerTrack *track, BOOL small) {
    NSArray<NSURL *> *urls = SGRPlayerNativeCoverURLs(track);
    return small ? urls.lastObject : urls.firstObject;
}

NSURL *SGRPlayerTrackCoverURL(SPTPlayerTrack *track, NSString *album, BOOL small) {
    return SGAlbumCoverStillURL(album) ?: SGRPlayerNativeCoverURL(track, small);
}

static dispatch_queue_t coverQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("spotifyglass.redesign.player.covers", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static NSURLSession *coverSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.defaultSessionConfiguration;
        configuration.requestCachePolicy = NSURLRequestReturnCacheDataElseLoad;
        configuration.timeoutIntervalForRequest = 20;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

NSProgress *SGRLoadTrackCover(NSURL *url, void (^done)(UIImage *image)) {
    if (!url) {
        done(nil);
        return nil;
    }
    NSProgress *progress = [NSProgress discreteProgressWithTotalUnitCount:1];
    void (^decode)(NSData *) = ^(NSData *data) {
        if (progress.cancelled) return;
        UIImage *image = [[UIImage imageWithData:data] imageByPreparingForDisplay];
        if (!image) SGLog(@"redesign player: the cover %@ did not come", url.lastPathComponent);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress.cancelled) return;
            progress.completedUnitCount = 1;
            done(image);
        });
    };
    if (url.isFileURL) {
        dispatch_async(coverQueue(), ^{ decode(progress.cancelled ? nil : [NSData dataWithContentsOfURL:url]); });
        return progress;
    }
    NSURLSessionDataTask *task = [coverSession() dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        dispatch_async(coverQueue(), ^{ decode(error ? nil : data); });
    }];
    __weak NSURLSessionDataTask *weakTask = task;
    progress.cancellationHandler = ^{ [weakTask cancel]; };
    [task resume];
    return progress;
}

// Phase 3 cover stage will be added once PlayerArtwork lease/morph helpers are ported.
static BOOL stateHolds(SPTPlayerState *state) { return !state || state.isPaused || !state.isPlaying || state.isLoading; }
static void occurrenceChanged(uint64_t epoch) {}
static void acceptStageReport(void) {}
static void stageFollows(void) {}
void SGRPlayerMixStageLostCover(void) {}
void SGRPlayerMixMorphChanged(BOOL hidden) {}
void SGRPlayerMixCoverLaidOut(void) {}

#pragma mark - wiring

@interface SGRMixWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGRMixWatcher
- (void)playerStateDidReport:(SPTPlayerState *)state {
    reconcile(YES);
}
- (void)playerStateDidChange:(SPTPlayerState *)state {
    // A new song's length, which the bands are placed by.
    layOutSliders();
    reconcile(NO);
}
@end

static SGRMixWatcher *sg_mixWatcher;

static void command(double position, long long relative) {
    os_unfair_lock_lock(&sg_clockLock);
    SGRCommandIntent issued = {.epoch = sg_clock.epoch, .serial = sg_latest.serial + 1, .watermark = sg_clock.sequence,
        .issueMediaTime = SG_MEDIA_CLOCK(), .issueWallTime = SG_WALL_CLOCK(), .rate = sg_clock.rate,
        .restartBefore = sg_clock.restartBefore, .target = NAN};
    if (isfinite(position)) {
        if (relative == 0) issued.target = position;
        if (relative == 1 && sg_clock.durationValid) issued.target = sg_clock.duration + position;
        if (relative == 2 && sg_clock.positionValid)
            issued.target = sg_clock.position + issued.rate * MAX(0., issued.issueMediaTime - sg_clock.mediaTime) + position;
    }
    issued.restartable = isfinite(issued.target) && issued.target < issued.restartBefore;
    sg_latest = issued;
    sg_clock.positionValid = NO;
    os_unfair_lock_unlock(&sg_clockLock);
}

%hook SPTEsperantoPlayer
- (id)seekTo:(double)position relative:(long long)relative options:(id)options creatorTimestampPositionMs:(double)creator {
    command(position, relative);
    return %orig;
}
- (id)skipToNextTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    command(NAN, 0);
    return %orig;
}
- (id)skipToPreviousTrackWithOptions:(id)options track:(id)track loggingParams:(id)params {
    command(0, 0);
    return %orig;
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    readOptions();
    sg_sliders = [NSHashTable weakObjectsHashTable];
    sg_mixWatcher = [SGRMixWatcher new];
    SGAddPlayerStateObserver(sg_mixWatcher);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    // Both are posted on the main thread.
    [center addObserverForName:SGAutoMixTransitionDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        reconcile(NO);
    }];
    [center addObserverForName:SGAutoMixPlayerOptionsDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        readOptions();
        bandsChanged();
    }];
}
