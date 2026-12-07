#import "AutoMixSmartEngine.h"
#import "AutoMix.h"
#import "AutoMixDSP.h"
#import "AutoMixMetadataProvider.h"
#import "AutoMixPlayerBridge.h"
#import "AutoMixQueueEngine.h"
#import "AutoMixTelemetry.h"
#import "AutoMixTempoEngine.h"
#import "Core/SGLog.h"
#import "Core/SGPrefs.h"
#import "Shared/Player/PlayerState.h"
#import <objc/message.h>
#include <math.h>

NSNotificationName const SGAutoMixStatusDidChangeNotification = @"spotifyglass.automix.statusChanged";

static BOOL sg_shuffling;
static NSUInteger sg_shuffleGeneration;
static NSString *sg_lastShuffledContextURI;
static NSString *sg_lastPrefetchPairKey;
static NSString *sg_lastTrackURI;
static BOOL sg_lastTrackHadServerPlan;

static id safeProp(id obj, NSString *name) {
    if (!obj) return nil;
    SEL sel = NSSelectorFromString(name);
    return [obj respondsToSelector:sel] ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}

BOOL SGAutoMixEnabled(void) {
    return SGFlag(SGKeyAutoMix, NO);
}

BOOL SGAutoMixSmartShuffleEnabled(void) {
    return SGFlag(SGKeyAutoMixSmartShuffle, YES);
}

BOOL SGAutoMixPreserveHandQueue(void) {
    return SGFlag(SGKeyAutoMixPreserveQueue, YES);
}

BOOL SGAutoMixTempoSyncEnabled(void) {
    return SGFlag(SGKeyAutoMixTempoSync, YES);
}

BOOL SGAutoMixTransitionDSPEnabled(void) {
    return SGFlag(SGKeyAutoMixTransitionDSP, YES);
}

BOOL SGAutoMixUsesBeatMatching(void) {
    return SGAutoMixCurrentStyle() == SGAutoMixBeatMatched;
}

NSInteger SGAutoMixBlendSeconds(void) {
    SGTransitionSettings s;
    if (SGTransitionSettingsRead(&s) && s.milliseconds > 0) {
        return MAX(1, MIN(12, (NSInteger)llround(s.milliseconds / 1000.0)));
    }
    return 5;
}

BOOL SGAutoMixContextAllowed(NSString *uri) {
    if (![uri isKindOfClass:NSString.class]) return NO;
    if ([uri hasPrefix:@"context://"]) uri = [uri substringFromIndex:10];
    NSArray<NSString *> *parts = [uri componentsSeparatedByString:@":"];
    if (parts.count < 2 || ![parts[0] isEqualToString:@"spotify"]) return NO;
    NSString *kind = parts[1];
    if (parts.count == 2) {
        return [kind isEqualToString:@"collection"];
    }
    if ([kind isEqualToString:@"collection"] || [kind isEqualToString:@"user"]) {
        if ([parts.lastObject isEqualToString:@"tracks"] || [parts.lastObject isEqualToString:@"collection"]) return YES;
        return [parts containsObject:@"playlist"];
    }
    return [kind isEqualToString:@"playlist"] || [kind isEqualToString:@"album"] ||
           [kind isEqualToString:@"station"] || [kind isEqualToString:@"radio"] || [kind isEqualToString:@"artist"];
}

BOOL SGAutoMixTrackAllowed(NSString *uri, NSString *provider) {
    if (![uri isKindOfClass:NSString.class] || ![uri hasPrefix:@"spotify:track:"]) return NO;
    return YES;
}

BOOL SGAutoMixHasTransition(NSDictionary *metadata) {
    if (![metadata isKindOfClass:NSDictionary.class]) return NO;
    id uri = metadata[@"automix.transition_uri"];
    if ([uri isKindOfClass:NSString.class] && [uri length]) return YES;
    for (NSString *key in @[@"audio.fade_out_duration", @"audio.fade_overlap", @"automix.fade_out_cuepoint.position"]) {
        id value = metadata[key];
        double number = 0;
        if ([value isKindOfClass:NSNumber.class]) number = [value doubleValue];
        else if ([value isKindOfClass:NSString.class]) {
            NSScanner *scanner = [NSScanner scannerWithString:value];
            if (![scanner scanDouble:&number] || !scanner.isAtEnd) continue;
        } else continue;
        if (isfinite(number) && number > 0) return YES;
    }
    return NO;
}

static BOOL eligibleState(SPTPlayerState *state) {
    if (!state) return NO;
    NSString *ctx = SGURIString(state.contextURI);
    NSString *uri = SGURIString(state.track.URI);
    return SGAutoMixContextAllowed(ctx) && SGAutoMixTrackAllowed(uri, state.track.provider);
}

static void prefetchActivePairIfNeeded(SPTPlayerState *state) {
    if (!state || !SGAutoMixEnabled() || !SGAutoMixUsesBeatMatching() || !eligibleState(state)) return;
    id track = state.track;
    id nextTrack = [state.future isKindOfClass:NSArray.class] ? state.future.firstObject : nil;
    NSString *curURI = SGURIString(safeProp(track, @"URI")) ?: @"";
    NSString *nextURI = SGURIString(safeProp(nextTrack, @"URI")) ?: @"";
    if (!curURI.length && !nextURI.length) return;

    SGAutoMixTrackFeatures *a = track ? SGAutoMixFeaturesForTrack(track) : nil;
    SGAutoMixTrackFeatures *b = nextTrack ? SGAutoMixFeaturesForTrack(nextTrack) : nil;
    BOOL needA = track && (!a || !isfinite(a.fadeOutTempoBPM) || a.fadeOutTempoBPM <= 0);
    BOOL needB = nextTrack && (!b || !isfinite(b.fadeInTempoBPM) || b.fadeInTempoBPM <= 0);
    if (!needA && !needB) return;

    NSString *pairKey = [NSString stringWithFormat:@"%@|%@", curURI, nextURI];
    if ([pairKey isEqualToString:sg_lastPrefetchPairKey]) return;
    sg_lastPrefetchPairKey = [pairKey copy];

    NSMutableArray *pair = [NSMutableArray arrayWithCapacity:2];
    if (track) [pair addObject:track];
    if (nextTrack) [pair addObject:nextTrack];
    SGAutoMixPrefetchFeaturesForTracks(pair, ^(NSUInteger totalResolved, NSUInteger reccoCount, NSUInteger deezerCount, NSUInteger cacheCount) {
        dispatch_block_t done = ^{
            SPTPlayerState *latest = SGPlayerState();
            if (latest && SGAutoMixEnabled() && eligibleState(latest)) {
                SGAutoMixTempoEngineTickState(latest);
            }
        };
        if (NSThread.isMainThread) done();
        else dispatch_async(dispatch_get_main_queue(), done);
    });
}

void SGAutoMixSmartTriggerShuffle(BOOL interactive) {
    dispatch_block_t run = ^{
        if (sg_shuffling) return;
        if (!SGAutoMixEnabled() || !SGAutoMixUsesBeatMatching()) return;
        SPTPlayerState *state = SGPlayerState();
        if (!state || !eligibleState(state)) return;

        NSString *ctxURI = SGURIString(state.contextURI) ?: @"";
        if (!interactive && ctxURI.length && [ctxURI isEqualToString:sg_lastShuffledContextURI]) return;

        sg_shuffling = YES;
        NSUInteger gen = ++sg_shuffleGeneration;
        SGAutoMixTelemetrySetShuffling(YES);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(12.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (sg_shuffling && sg_shuffleGeneration == gen) {
                sg_shuffling = NO;
                SGAutoMixTelemetrySetShuffling(NO);
                SGLog(@"automix: smart shuffle watchdog reset after 12s");
            }
        });
        SGAutoMixPlayerBridgeFetchQueue(^(id currentTrack, NSArray *futureTracks, id queueObject, NSString *revision) {
            SGAutoMixEngineComputeOrder(currentTrack, futureTracks, SGAutoMixPreserveHandQueue(), ^(SGAutoMixEngineResult *result) {
                if (sg_shuffleGeneration != gen) return;
                if (result.status == SGAutoMixPreflightReady) {
                    if (ctxURI.length) sg_lastShuffledContextURI = [ctxURI copy];
                    if (result.hasAcousticSignals && result.orderChanged) {
                        SGAutoMixPlayerBridgeApplyQueue(result.reorderedTracks, queueObject, revision, ^(BOOL applied, NSString *reason) {
                            if (sg_shuffleGeneration != gen) return;
                            sg_shuffling = NO;
                            SGAutoMixTelemetryRecordShuffle(result, applied, reason);
                            SGLog(@"automix: smart shuffle applied=%d (%@)", applied, reason ?: @"ok");
                            if (applied) SGAutoMixTempoEngineTickState(SGPlayerState());
                        });
                    } else {
                        sg_shuffling = NO;
                        NSString *reason = !result.hasAcousticSignals ? @"no BPM data" : @"already optimal";
                        SGAutoMixTelemetryRecordShuffle(result, NO, reason);
                        SGAutoMixTempoEngineTickState(SGPlayerState());
                    }
                } else {
                    sg_shuffling = NO;
                    SGAutoMixTelemetryRecordShuffle(result, NO, result.shortSummary);
                }
            });
        });
    };
    if (NSThread.isMainThread) run();
    else dispatch_async(dispatch_get_main_queue(), run);
}

BOOL SGAutoMixSmartPreviewTransition(void) {
    SPTPlayerState *state = SGPlayerState();
    id player = SGAutoMixPlayerBridgeActivePlayer();
    SEL seekSelector = NSSelectorFromString(@"seekTo:");
    if (!state || !player || ![player respondsToSelector:seekSelector]) return NO;
    if (![state.future isKindOfClass:NSArray.class] || !state.future.count) return NO;
    double duration = state.duration;
    if (!isfinite(duration)) return NO;

    NSInteger blendSecs = SGAutoMixUsesBeatMatching()
        ? SGAutoMixAdaptiveBlendSeconds(state.track, state.future.firstObject, SGAutoMixBlendSeconds(), NULL)
        : SGAutoMixBlendSeconds();
    double rampDur = MIN(6.0, MAX(3.0, blendSecs * 0.75));
    double lead = MIN(22.0, MAX(16.0, blendSecs + rampDur + 3.0));
    if (duration <= lead + 2.0) {
        if (duration > 17.0) lead = 15.0;
        else return NO;
    }
    ((id (*)(id, SEL, double))objc_msgSend)(player, seekSelector, duration - lead);
    SGAutoMixTempoEngineTickState(state);
    return YES;
}

void SGAutoMixSmartSettingsChanged(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGAutoMixSmartSettingsChanged(); });
        return;
    }
    SPTPlayerState *state = SGPlayerState();
    if (SGAutoMixEnabled() && SGAutoMixUsesBeatMatching() &&
        (SGAutoMixTempoSyncEnabled() || SGAutoMixTransitionDSPEnabled()) && eligibleState(state)) {
        SGAutoMixTempoEngineTickState(state);
        prefetchActivePairIfNeeded(state);
    } else {
        SGAutoMixTempoEngineReset();
    }
}

NSString *SGAutoMixSmartDetails(void) {
    SPTPlayerState *state = SGPlayerState();
    NSMutableArray *lines = [NSMutableArray array];
    SGTransitionFacts *facts = SGAutoMixCurrentTransition();
    if (facts) {
        NSString *kindName = facts.kind == SGTransitionKindSpotifyAutomix ? @"Spotify Beat-Matched"
            : (facts.kind == SGTransitionKindCrossfade ? @"Crossfade" : @"None");
        [lines addObject:[NSString stringWithFormat:@"Active transition: %@", kindName]];
    }
    NSString *curFeat = SGAutoMixTrackFeatureLine(state.track);
    id nextTrack = [state.future isKindOfClass:NSArray.class] ? state.future.firstObject : nil;
    NSString *nextFeat = SGAutoMixTrackFeatureLine(nextTrack);
    NSString *pairDiag = SGAutoMixPairDiagnostics(state.track, nextTrack);
    if (curFeat.length || nextFeat.length || pairDiag.length) {
        if (curFeat.length) [lines addObject:[NSString stringWithFormat:@"Current: %@", curFeat]];
        if (nextFeat.length) [lines addObject:[NSString stringWithFormat:@"Next: %@", nextFeat]];
        if (pairDiag.length) [lines addObject:pairDiag];
    }
    [lines addObject:SGAutoMixTempoEngineStatusLine()];
    [lines addObject:SGAutoMixDSPStatusSummary()];
    [lines addObject:SGAutoMixTelemetryDetailsBlock()];
    return [lines componentsJoinedByString:@"\n"];
}

NSString *SGAutoMixSmartShuffleStatus(void) {
    return SGAutoMixTelemetryShuffleStatus();
}

NSString *SGAutoMixSmartTelemetrySummary(void) {
    return SGAutoMixTelemetrySummary();
}

@interface SGAutoMixSmartObserver : NSObject <SGPlayerStateObserver>
@end

@implementation SGAutoMixSmartObserver
- (void)handleState:(SPTPlayerState *)state {
    if (!state) return;
    if (SGAutoMixEnabled() && eligibleState(state)) {
        SGAutoMixTempoEngineTickState(state);
        prefetchActivePairIfNeeded(state);
        NSString *uri = SGURIString(state.track.URI);
        if (uri.length && sg_lastTrackURI.length && ![uri isEqualToString:sg_lastTrackURI]) {
            BOOL wasDSP = !sg_lastTrackHadServerPlan && SGAutoMixTempoEngineDidEngageForLastTransition();
            SGAutoMixTelemetryRecordTransition(sg_lastTrackHadServerPlan, wasDSP);
        }
        sg_lastTrackURI = [uri copy];
        SGTransitionFacts *facts = SGAutoMixCurrentTransition();
        sg_lastTrackHadServerPlan = (facts && facts.kind == SGTransitionKindSpotifyAutomix);
        if (!state.isPaused && SGAutoMixUsesBeatMatching() && SGAutoMixSmartShuffleEnabled()) {
            NSString *ctxURI = SGURIString(state.contextURI);
            if (ctxURI.length && ![ctxURI isEqualToString:sg_lastShuffledContextURI]) {
                SGAutoMixSmartTriggerShuffle(NO);
            }
        }
    } else {
        sg_lastTrackURI = nil;
        sg_lastTrackHadServerPlan = NO;
        SGAutoMixTempoEngineReset();
    }
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    [self handleState:state];
}

- (void)playerUpNextDidChange:(SPTPlayerState *)state {
    [self handleState:state];
}
@end

void SGAutoMixSmartEngineStart(void) {
    static SGAutoMixSmartObserver *observer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SGAutoMixDSPRegister();
        observer = [SGAutoMixSmartObserver new];
        SGAddPlayerStateObserver(observer);
        SGLog(@"automix: Smart AutoMix & Transition DSP engine started");
    });
}
