#import "AutoMix.h"
#import "AutoMixEchoOutDSP.h"
#import "SGAutoMixDualDeckController.h"
#import "AutoMixMetadataProvider.h"
#import "AutoMixPlayerBridge.h"
#import "AutoMixQueueEngine.h"
#import "AutoMixTelemetry.h"
#import "SGTransitionFacts.h"
#import "SGTransitionFactsInternal.h"
#import "Core/SGPrefs.h"
#import "Core/SGLog.h"
#import "Shared/Lossless/SGLosslessStore.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Sing/Sing.h"
#import <objc/message.h>
#include <math.h>

BOOL SGAutoMixSingIsOn(void) {
    return SGSingOn();
}

static id sg_preferences;
static id sg_state;
static __weak id sg_player;
static BOOL sg_writing;
static BOOL sg_shuffling;
static NSUInteger sg_shuffleGeneration;
static NSString *sg_applied;
static NSString *sg_lastShuffledContextURI;
static NSString *sg_lastPrefetchPairKey;
static NSString *sg_promptedContextURI;
static NSString *sg_armedPairKey;
static NSString *sg_status = @"Waiting for Spotify's player";
static NSString *sg_lastTransition, *sg_lastTrackURI, *sg_lastEngine;
static NSString *const kSavedPreferences = @"spotifyglass.automix.savedPreferences";

id SGAutoMixSpotifyPreferences(void) {
    return sg_preferences;
}

static id get(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    return [object respondsToSelector:selector] ? ((id (*)(id, SEL))objc_msgSend)(object, selector) : nil;
}

static BOOL available(id preferences) {
    for (NSString *selector in @[@"audioAutomix", @"setAudioAutomix:", @"audioCrossfade", @"setAudioCrossfade:",
                                 @"audioCrossfadeTime", @"setAudioCrossfadeTime:"]) {
        if (![preferences respondsToSelector:NSSelectorFromString(selector)]) return NO;
    }
    return YES;
}

static BOOL readBool(id preferences, NSString *name) {
    return ((BOOL (*)(id, SEL))objc_msgSend)(preferences, NSSelectorFromString(name));
}

static NSInteger readTime(id preferences) {
    return ((NSInteger (*)(id, SEL))objc_msgSend)(preferences, NSSelectorFromString(@"audioCrossfadeTime"));
}

static NSDictionary *snapshot(void) {
    id value = [NSUserDefaults.standardUserDefaults objectForKey:kSavedPreferences];
    if (![value isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *key in @[@"automix", @"crossfade", @"time"]) {
        if (![value[key] isKindOfClass:NSNumber.class]) return nil;
    }
    return value;
}

static void setStatus(NSString *status) {
    if ([sg_status isEqualToString:status]) return;
    sg_status = [status copy];
    SGLog(@"automix: %@", status);
    [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixStatusDidChangeNotification object:nil];
}

static NSString *sg_lastWriteKey;
static NSTimeInterval sg_lastWriteTime = 0;

static BOOL writePreferences(BOOL automix, BOOL crossfade, NSInteger time) {
    if (!available(sg_preferences)) return NO;
    sg_writing = YES;
    @try {
        if (readTime(sg_preferences) != time)
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(sg_preferences, NSSelectorFromString(@"setAudioCrossfadeTime:"), time);
        if (readBool(sg_preferences, @"audioCrossfade") != crossfade)
            ((void (*)(id, SEL, BOOL))objc_msgSend)(sg_preferences, NSSelectorFromString(@"setAudioCrossfade:"), crossfade);
        if (readBool(sg_preferences, @"audioAutomix") != automix)
            ((void (*)(id, SEL, BOOL))objc_msgSend)(sg_preferences, NSSelectorFromString(@"setAudioAutomix:"), automix);
        return YES;
    } @catch (NSException *exception) {
        SGLog(@"automix: preferences failed: %@", exception.reason);
        return NO;
    } @finally {
        sg_writing = NO;
    }
}

static void restorePreferences(void) {
    NSDictionary *saved = snapshot();
    if (!saved) return;
    if (writePreferences([saved[@"automix"] boolValue], [saved[@"crossfade"] boolValue], [saved[@"time"] integerValue])) {
        [NSUserDefaults.standardUserDefaults removeObjectForKey:kSavedPreferences];
        sg_applied = nil;
    }
}

void SGAutoMixRestorePreferences(void) {
    if (NSThread.isMainThread) restorePreferences();
}

static NSDictionary *metadata(id track) {
    id value = get(track, @"metadata");
    return [value isKindOfClass:NSDictionary.class] ? value : @{};
}

static BOOL eligibleState(id state) {
    NSString *context = SGURIString(get(state, @"contextURI"));
    id track = get(state, @"track");
    if (!SGAutoMixContextAllowed(context) || !SGAutoMixTrackAllowed(SGURIString(get(track, @"URI")), get(track, @"provider"))) return NO;
    id future = get(state, @"future");
    if ([future isKindOfClass:NSArray.class] && [future count]) {
        id next = [future firstObject];
        if (!SGAutoMixTrackAllowed(SGURIString(get(next, @"URI")), get(next, @"provider"))) return NO;
    }
    return YES;
}

static void apply(void);

static void prefetchActivePairIfNeeded(id state) {
    if (!state || !SGAutoMixEnabled() || !SGAutoMixUsesBeatMatching() || !eligibleState(state)) return;
    id track = get(state, @"track");
    id future = get(state, @"future");
    id nextTrack = [future isKindOfClass:NSArray.class] ? [(NSArray *)future firstObject] : nil;
    NSString *curURI = SGURIString(get(track, @"URI")) ?: @"";
    NSString *nextURI = SGURIString(get(nextTrack, @"URI")) ?: @"";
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
            id latest = SGPlayerState() ?: sg_state;
            if (latest && SGAutoMixEnabled() && eligibleState(latest)) {
                sg_state = latest;
                apply();
            }
        };
        if (NSThread.isMainThread) done();
        else dispatch_async(dispatch_get_main_queue(), done);
    });
}

static void apply(void) {
    if (sg_writing) return;
    SGAutoMixDualDeckSetupObservers();
    if (!SGAutoMixEnabled()) {
        SGAutoMixEchoOutDSPDisarm();
        SGAutoMixDualDeckDisarm();
        sg_armedPairKey = nil;
        restorePreferences();
        SGAutoMixUpdateTransitionFacts(nil, SGTransitionKindNone, NO, 0, 0, 0, 0);
        setStatus(@"Off · Spotify's playback settings");
        return;
    }
    if (!sg_state) { setStatus(@"Waiting for Spotify's player"); return; }
    if (!eligibleState(sg_state)) {
        SGAutoMixEchoOutDSPDisarm();
        SGAutoMixDualDeckDisarm();
        sg_armedPairKey = nil;
        restorePreferences();
        SGAutoMixUpdateTransitionFacts(nil, SGTransitionKindNone, NO, 0, 0, 0, 0);
        setStatus(@"Spotify's settings · outside selected music contexts");
        return;
    }
    if (!available(sg_preferences)) { setStatus(@"Waiting for Spotify's playback preferences"); return; }

    id track = get(sg_state, @"track");
    id future = get(sg_state, @"future");
    id nextTrack = [future isKindOfClass:NSArray.class] ? [(NSArray *)future firstObject] : nil;
    NSString *curURI = SGURIString(get(track, @"URI")) ?: @"";
    NSString *nextURI = SGURIString(get(nextTrack, @"URI")) ?: @"";
    BOOL planned = SGAutoMixHasTransition(metadata(track));
    BOOL beat = SGAutoMixUsesBeatMatching();
    BOOL nativeAutomixOn = readBool(sg_preferences, @"audioAutomix");

    SEL durSel = NSSelectorFromString(@"duration");
    double duration = [sg_state respondsToSelector:durSel] ? ((double (*)(id, SEL))objc_msgSend)(sg_state, durSel) : 0;
    if (!isfinite(duration) || duration < 0) duration = 0;

    NSString *curTitle = metadata(track)[@"title"] ?: @"";
    NSString *nextTitle = metadata(nextTrack)[@"title"] ?: @"";
    double nextDuration = [nextTrack respondsToSelector:durSel] ? ((double (*)(id, SEL))objc_msgSend)(nextTrack, durSel) : 0;
    NSString *toPath = (beat && !planned && SGAutoMixDualDeckEnabled() && !SGSingOn() && nextURI.length)
        ? SGLosslessStoreFile(nextURI, nextTitle, nextDuration) : nil;
    BOOL dualDeckEligible = (toPath.length > 0);

    NSString *blendReason = nil;
    BOOL isClash = NO;
    NSInteger blendSecs = SGAutoMixBlendSeconds();
    if (beat && !planned && !dualDeckEligible) {
        blendSecs = SGAutoMixAdaptiveBlendSeconds(track, nextTrack, blendSecs, &blendReason, &isClash);
    }
    BOOL echoMode = (beat && !planned && !dualDeckEligible && isClash && SGAutoMixEchoOutEnabled());
    if (echoMode) blendSecs = 1;

    BOOL desiredAutomix = beat || nativeAutomixOn;
    BOOL fade = !(beat && planned) && !dualDeckEligible;
    NSInteger time = (beat && planned) ? readTime(sg_preferences) : (fade ? blendSecs * 1000 : 0);
    if (beat && !planned && !dualDeckEligible && nativeAutomixOn && time <= 0) {
        time = readTime(sg_preferences);
    }
    NSString *signature = [NSString stringWithFormat:@"%d:%d:%ld", desiredAutomix, fade, (long)time];
    NSString *writeKey = [NSString stringWithFormat:@"%@|%@|%@", curURI, nextURI, signature];
    NSTimeInterval nowTime = NSProcessInfo.processInfo.systemUptime;
    BOOL recentlyWroteSamePair = [writeKey isEqualToString:sg_lastWriteKey] && (nowTime - sg_lastWriteTime) < 1.5;
    if (![signature isEqualToString:sg_applied] && !recentlyWroteSamePair) {
        if (!snapshot()) {
            NSDictionary *saved = @{@"automix": @(nativeAutomixOn),
                @"crossfade": @(readBool(sg_preferences, @"audioCrossfade")), @"time": @(readTime(sg_preferences))};
            [NSUserDefaults.standardUserDefaults setObject:saved forKey:kSavedPreferences];
        }
        if (!writePreferences(desiredAutomix, fade, time)) { setStatus(@"Spotify's playback preferences unavailable"); return; }
        sg_applied = signature;
        sg_lastWriteKey = writeKey;
        sg_lastWriteTime = nowTime;
    }

    if (beat && planned) {
        // Strict Tier 1 DSP bypass: never layer custom DSP over Spotify's native beat-matched mix
        SGAutoMixEchoOutDSPDisarm();
        SGAutoMixDualDeckDisarm();
        sg_armedPairKey = nil;
        SGAutoMixUpdateTransitionFacts(sg_state, SGTransitionKindSpotifyAutomix, NO, 0, 0, 0, 0);
        setStatus(@"Tier 1 · Spotify beat-matched");
    } else if (beat && SGAutoMixDualDeckEnabled() && !SGSingOn()) {
        if (dualDeckEligible) {
            SGAutoMixEchoOutDSPDisarm();
            BOOL paused = [sg_state respondsToSelector:@selector(isPaused)] && [(SPTPlayerState *)sg_state isPaused];
            double pos = paused ? [(SPTPlayerState *)sg_state positionAsOfTimestamp] : [(SPTPlayerState *)sg_state position];
            NSString *pairKey = [NSString stringWithFormat:@"T2|%@|%@", curURI, nextURI];
            if (!paused && duration > 1.5 && (duration - pos) > 1.5) {
                if (![pairKey isEqualToString:sg_armedPairKey]) {
                    NSString *fromPath = curURI.length ? SGLosslessStoreFile(curURI, curTitle, duration) : nil;
                    SGAutoMixDualDeckArm(curURI, fromPath, duration, pos, nextURI, toPath, blendSecs);
                    sg_armedPairKey = [pairKey copy];
                } else {
                    SGAutoMixDualDeckSyncPosition(pos);
                }
            } else if (paused) {
                SGAutoMixDualDeckDisarm();
                sg_armedPairKey = nil;
            }
            SGAutoMixUpdateTransitionFacts(sg_state, SGTransitionKindDualDeck, duration > blendSecs,
                                           MAX(0, duration - blendSecs), duration, 0, blendSecs);
            setStatus([NSString stringWithFormat:@"Tier 2 · Dual-Deck (%lds)", (long)blendSecs]);
            return;
        }
        SGAutoMixDualDeckDisarm();
    }
    if (echoMode) {
        BOOL paused = [sg_state respondsToSelector:@selector(isPaused)] && [(SPTPlayerState *)sg_state isPaused];
        double pos = paused ? [(SPTPlayerState *)sg_state positionAsOfTimestamp] : [(SPTPlayerState *)sg_state position];
        double remaining = (duration > 0 && isfinite(pos)) ? (duration - pos) : 0;
        NSString *curURI = SGURIString(get(track, @"URI")) ?: @"";
        NSString *nextURI = SGURIString(get(nextTrack, @"URI")) ?: @"";
        NSString *pairKey = [NSString stringWithFormat:@"%@|%@", curURI, nextURI];
        if (!paused && remaining > 2.5) {
            if (![pairKey isEqualToString:sg_armedPairKey]) {
                SGAutoMixTrackFeatures *a = track ? SGAutoMixFeaturesForTrack(track) : nil;
                double beatSec = (a && isfinite(a.fadeOutTempoBPM) && a.fadeOutTempoBPM > 0) ? (60.0 / a.fadeOutTempoBPM) : 0.50;
                SGAutoMixEchoOutDSPArm(remaining, beatSec);
                sg_armedPairKey = [pairKey copy];
            }
        } else if (paused) {
            SGAutoMixEchoOutDSPDisarm();
            sg_armedPairKey = nil;
        }
        SGAutoMixUpdateTransitionFacts(sg_state, SGTransitionKindEchoOut, duration > 1.0, MAX(0, duration - 1.0), duration, 0, 1.0);
        setStatus(@"Tier 3B · Echo-out (dry Track B)");
    } else {
        SGAutoMixEchoOutDSPDisarm();
        sg_armedPairKey = nil;
        SGAutoMixUpdateTransitionFacts(sg_state, SGTransitionKindCrossfade, duration > blendSecs,
                                       MAX(0, duration - blendSecs), duration, 0, blendSecs);
        if (beat) {
            setStatus([NSString stringWithFormat:@"Tier 3A · %lds (%@)", (long)blendSecs, blendReason ?: @"bar-aligned"]);
        } else {
            setStatus([NSString stringWithFormat:@"Crossfade · %lds", (long)blendSecs]);
        }
    }
}

void SGAutoMixPlayerAvailable(id player) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGAutoMixPlayerAvailable(player); });
        return;
    }
    sg_player = player;
}

BOOL SGAutoMixApplyCurrentPlayback(void) {
    if (!NSThread.isMainThread) return NO;
    id activePlayer = SGAutoMixPlayerBridgeActivePlayer() ?: sg_player;
    id state = SGPlayerState() ?: get(activePlayer, @"state") ?: sg_state;
    if (state) sg_state = state;
    sg_applied = nil;
    sg_armedPairKey = nil;
    sg_lastShuffledContextURI = nil;
    apply();
    SGLog(@"automix: Apply enabled=%d state=%@ player=%@ preferences=%@ result=%@", SGAutoMixEnabled(),
        NSStringFromClass([state class]), NSStringFromClass([activePlayer class]), NSStringFromClass([sg_preferences class]), sg_status);
    BOOL ok = SGAutoMixEnabled() && state && eligibleState(state) && available(sg_preferences) && sg_applied != nil;
    if (ok) {
        prefetchActivePairIfNeeded(state);
        if (SGAutoMixUsesBeatMatching() && SGAutoMixSmartShuffleEnabled()) {
            SGAutoMixTriggerSmartShuffle(YES);
        }
    }
    return ok;
}

BOOL SGAutoMixPreviewTransition(void) {
    if (!SGAutoMixApplyCurrentPlayback()) return NO;
    id player = SGAutoMixPlayerBridgeActivePlayer() ?: sg_player;
    SEL durationSelector = NSSelectorFromString(@"duration");
    SEL seekSelector = NSSelectorFromString(@"seekTo:");
    id future = get(sg_state, @"future");
    if (![player respondsToSelector:seekSelector] || ![sg_state respondsToSelector:durationSelector]
        || ![future isKindOfClass:NSArray.class] || ![future count]) return NO;
    double duration = ((double (*)(id, SEL))objc_msgSend)(sg_state, durationSelector);
    if (!isfinite(duration) || duration <= 15) return NO;
    ((id (*)(id, SEL, double))objc_msgSend)(player, seekSelector, duration - 15);
    sg_armedPairKey = nil;
    id track = get(sg_state, @"track");
    id nextTrack = [(NSArray *)future firstObject];
    BOOL planned = SGAutoMixHasTransition(metadata(track));
    BOOL isClash = NO;
    SGAutoMixAdaptiveBlendSeconds(track, nextTrack, SGAutoMixBlendSeconds(), NULL, &isClash);
    if (!planned && SGAutoMixUsesBeatMatching() && isClash && SGAutoMixEchoOutEnabled()) {
        SGAutoMixTrackFeatures *a = track ? SGAutoMixFeaturesForTrack(track) : nil;
        double beatSec = (a && isfinite(a.fadeOutTempoBPM) && a.fadeOutTempoBPM > 0) ? (60.0 / a.fadeOutTempoBPM) : 0.50;
        SGAutoMixEchoOutDSPArm(15.0, beatSec);
    }
    return YES;
}

void SGAutoMixPreferencesAvailable(id preferences) {
    dispatch_block_t update = ^{
        if (sg_preferences == preferences || !available(preferences)) return;
        sg_applied = nil;
        sg_preferences = preferences;
        SGLog(@"automix: captured playback preferences from %@", NSStringFromClass([preferences class]));
        apply();
    };
    if (NSThread.isMainThread) update(); else dispatch_async(dispatch_get_main_queue(), update);
}

void SGAutoMixPreferenceChanged(id preferences, NSString *key, id value) {
    if (!NSThread.isMainThread || sg_writing || preferences != sg_preferences || !snapshot()) return;
    NSMutableDictionary *saved = [snapshot() mutableCopy];
    saved[key] = value;
    [NSUserDefaults.standardUserDefaults setObject:saved forKey:kSavedPreferences];
    sg_applied = nil;
}

void SGAutoMixPlayerStateChanged(id state) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGAutoMixPlayerStateChanged(state); });
        return;
    }
    sg_state = state;
    // A track change reports the outgoing selection, not proof of an audible mix.
    if (SGAutoMixEnabled() && eligibleState(state)) {
        prefetchActivePairIfNeeded(state);
        id track = get(state, @"track");
        NSString *uri = SGURIString(get(track, @"URI"));
        if (uri.length && sg_lastTrackURI.length && ![uri isEqualToString:sg_lastTrackURI]) {
            BOOL wasServer = [sg_lastEngine isEqualToString:@"Tier 1 (Spotify)"];
            BOOL wasEcho = [sg_lastEngine isEqualToString:@"Tier 3B (Echo-Out)"];
            BOOL wasDualDeck = [sg_lastEngine isEqualToString:@"Tier 2 (Dual-Deck)"];
            if (wasEcho) SGAutoMixEchoOutDSPOnTrackSwitch();
            else SGAutoMixEchoOutDSPDisarm();
            if (!wasDualDeck && SGAutoMixDualDeckIsActive()) {
                SGAutoMixDualDeckAbortNow();
            }
            sg_armedPairKey = nil;
            SGAutoMixTelemetryRecordTransition(wasServer, wasEcho);

            NSString *engine = sg_lastEngine ?: @"Tier 3A (Fade)";
            NSString *shortEngine = [engine containsString:@"Tier 1"] ? @"Tier 1 Plan" :
                ([engine containsString:@"Tier 2"] ? @"Tier 2 Dual-Deck" :
                ([engine containsString:@"3B"] ? @"Tier 3B Echo" : @"Tier 3A Fade"));
            NSDateFormatter *clock = [NSDateFormatter new];
            clock.dateFormat = @"HH:mm";
            sg_lastTransition = [NSString stringWithFormat:@"%@ · %@",
                [clock stringFromDate:NSDate.date], shortEngine];
            [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixStatusDidChangeNotification object:nil];
        }
        sg_lastTrackURI = [uri copy];
        id future = get(state, @"future");
        id nextTrack = [future isKindOfClass:NSArray.class] ? [(NSArray *)future firstObject] : nil;
        BOOL planned = SGAutoMixUsesBeatMatching() && SGAutoMixHasTransition(metadata(track));
        BOOL isClash = NO;
        if (SGAutoMixUsesBeatMatching() && !planned) {
            SGAutoMixAdaptiveBlendSeconds(track, nextTrack, SGAutoMixBlendSeconds(), NULL, &isClash);
        }
        BOOL isDualDeck = SGAutoMixUsesBeatMatching() && !planned && SGAutoMixDualDeckEnabled()
            && !SGSingOn() && SGAutoMixDualDeckIsActive();
        sg_lastEngine = planned ? @"Tier 1 (Spotify)"
            : (isDualDeck ? @"Tier 2 (Dual-Deck)"
            : ((SGAutoMixUsesBeatMatching() && isClash && SGAutoMixEchoOutEnabled()) ? @"Tier 3B (Echo-Out)" : @"Tier 3A (Fade)"));

        BOOL paused = [state respondsToSelector:@selector(isPaused)] && [(SPTPlayerState *)state isPaused];
        NSString *ctxURI = SGURIString(get(state, @"contextURI"));
        if (!paused && SGAutoMixUsesBeatMatching() && SGAutoMixSmartShuffleEnabled()
            && ctxURI.length && ![ctxURI isEqualToString:sg_lastShuffledContextURI]) {
            SGAutoMixTriggerSmartShuffle(NO);
        }
    } else {
        sg_lastTrackURI = nil;
        sg_lastEngine = nil;
        sg_armedPairKey = nil;
        SGAutoMixEchoOutDSPDisarm();
    }
    apply();
    dispatch_async(dispatch_get_main_queue(), ^{
        SGAutoMixRefreshTransition();
    });
}

void SGAutoMixSwitchToCrossfadeFallback(void) {
    SGLog(@"automix: context fell back to Crossfade (preserving beat-matched style)");
    SGAutoMixSettingsChanged();
}

void SGAutoMixTriggerSmartShuffle(BOOL interactive) {
    dispatch_block_t run = ^{
        if (sg_shuffling) return;
        if (!SGAutoMixEnabled() || !SGAutoMixUsesBeatMatching()) return;
        id state = SGPlayerState() ?: sg_state;
        if (!state || !eligibleState(state)) return;

        NSString *ctxURI = SGURIString(get(state, @"contextURI")) ?: @"";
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
                            apply();
                        });
                    } else {
                        sg_shuffling = NO;
                        NSString *reason = !result.hasAcousticSignals ? @"no BPM data" : @"already optimal";
                        SGAutoMixTelemetryRecordShuffle(result, NO, reason);
                        apply();
                    }
                } else {
                    sg_shuffling = NO;
                    SGAutoMixTelemetryRecordShuffle(result, NO, result.shortSummary);
                    if (result.status == SGAutoMixPreflightInsufficientTracks || result.status == SGAutoMixPreflightLowMixability) {
                        BOOL shouldPrompt = interactive || (ctxURI.length && ![ctxURI isEqualToString:sg_promptedContextURI]);
                        if (shouldPrompt) {
                            if (ctxURI.length) sg_promptedContextURI = [ctxURI copy];
                            SGAutoMixSwitchToCrossfadeFallback();
                        }
                    }
                }
            });
        });
    };
    if (NSThread.isMainThread) run();
    else dispatch_async(dispatch_get_main_queue(), run);
}

NSString *SGAutoMixShuffleStatus(void) {
    return SGAutoMixTelemetryShuffleStatus();
}

void SGAutoMixSettingsChanged(void) {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ SGAutoMixSettingsChanged(); }); return; }
    sg_applied = nil;
    apply();
    dispatch_async(dispatch_get_main_queue(), ^{
        SGAutoMixRefreshTransition();
    });
}

NSString *SGAutoMixStatus(void) {
    return sg_status;
}

NSString *SGAutoMixLastTransition(void) {
    return sg_lastTransition;
}

// Spotify writes fade times in milliseconds on long songs and seconds on short ones. Decide the
// unit once for the whole plan: judging each value alone turns a 100 s start + 5 s overlap into
// 100 s..1,005 s.
static double planScale(double start, double length, double duration) {
    if (duration > 0) return (start > duration || (length > duration && length > 12)) ? 1000.0 : 1.0;
    return (start > 3600.0 || length > 3600.0) ? 1000.0 : 1.0;
}

static double metadataNumber(NSDictionary *metadata, NSString *key) {
    id value = metadata[key];
    if ([value isKindOfClass:NSNumber.class]) return [value doubleValue];
    if (![value isKindOfClass:NSString.class]) return NAN;
    double number;
    NSScanner *scanner = [NSScanner scannerWithString:value];
    return [scanner scanDouble:&number] && scanner.isAtEnd ? number : NAN;
}

BOOL SGAutoMixMixWindow(double *outStart, double *outEnd, NSString **outNext) {
    // The newest report, not the last one AutoMix applied: a skip or a queue edit can land between
    // observer callbacks, and the pill must follow the song that is actually current.
    id state = SGPlayerState() ?: sg_state;
    if (!SGAutoMixEnabled() || !state || !eligibleState(state)) return NO;
    NSDictionary *details = metadata(get(state, @"track"));
    SEL durationSelector = NSSelectorFromString(@"duration");
    double duration = [state respondsToSelector:durationSelector]
        ? ((double (*)(id, SEL))objc_msgSend)(state, durationSelector) : 0;
    if (!isfinite(duration) || duration < 0) duration = 0;
    // apply()'s rule: Spotify's plan only when Smart blend supplied one; every other case is the
    // configured crossfade over the song's end, so the pill and the sound always name one window.
    BOOL planned = SGAutoMixUsesBeatMatching() && SGAutoMixHasTransition(details);
    double start, length;
    BOOL isClash = NO;
    if (planned) {
        double rawLength = metadataNumber(details, @"audio.fade_out_duration");
        if (!isfinite(rawLength) || rawLength <= 0) rawLength = metadataNumber(details, @"audio.fade_overlap");
        if (details[@"audio.fade_out_start_time"] != nil) {
            double rawStart = metadataNumber(details, @"audio.fade_out_start_time");
            double scale = planScale(rawStart, rawLength, duration);
            start = rawStart / scale;
            length = rawLength / scale;
        } else {
            double rawStop = metadataNumber(details, @"media.stop_position");
            if (isfinite(rawStop) && rawStop > 0 && isfinite(rawLength) && rawLength > 0) {
                double scale = planScale(rawStop, rawLength, duration);
                length = rawLength / scale;
                start = (rawStop / scale) - length;
            } else if (duration > 0 && isfinite(rawLength) && rawLength > 0) {
                double scale = planScale(0, rawLength, duration);
                length = rawLength / scale;
                start = duration - length;
            } else {
                return NO;
            }
        }
        if (!isfinite(length) || length <= 0) return NO;
    } else {
        id future = get(state, @"future");
        id nextTrack = [future isKindOfClass:NSArray.class] ? [(NSArray *)future firstObject] : nil;
        length = SGAutoMixUsesBeatMatching()
            ? SGAutoMixAdaptiveBlendSeconds(get(state, @"track"), nextTrack, SGAutoMixBlendSeconds(), NULL, &isClash)
            : SGAutoMixBlendSeconds();
        if (duration <= length) return NO;
        start = duration - length;
    }
    if (!isfinite(start) || start < 0 || (duration > 0 && start >= duration)) return NO;
    NSString *next = nil;
    id future = get(state, @"future");
    NSArray *tracks = [future isKindOfClass:NSArray.class] ? future : @[];
    id transition = details[@"automix.transition_uri"];
    BOOL named = planned && [transition isKindOfClass:NSString.class];
    for (id track in tracks) {
        if (named && ![SGURIString(get(track, @"URI")) isEqualToString:transition]) continue;
        id title = get(track, @"trackTitle");
        if ([title isKindOfClass:NSString.class]) next = title;
        break;   // the plan's own song, or the next one for the crossfade
    }
    if (outStart) *outStart = start;
    if (outEnd) *outEnd = MIN(start + length, duration > 0 ? duration : start + length);
    if (outNext) *outNext = next;
    return YES;
}

NSString *SGAutoMixTransitionDetails(void) {
    id state = SGPlayerState() ?: sg_state;
    NSDictionary *details = metadata(get(state, @"track"));
    NSMutableArray *lines = [NSMutableArray array];
    [lines addObject:(sg_player ?: SGAutoMixPlayerBridgeActivePlayer()) ? @"Playback controls: connected" : @"Playback controls: waiting for the player"];
    if (available(sg_preferences)) {
        [lines addObject:[NSString stringWithFormat:@"Spotify AutoMix: %@", readBool(sg_preferences, @"audioAutomix") ? @"on" : @"off"]];
        [lines addObject:[NSString stringWithFormat:@"Spotify crossfade: %@ · %.1f s", readBool(sg_preferences, @"audioCrossfade") ? @"on" : @"off", readTime(sg_preferences) / 1000.0]];
    } else [lines addObject:@"Playback settings: waiting for Spotify"];
    [lines addObject:@"\nTransition metadata:"];
    NSUInteger before = lines.count;
    for (NSString *key in @[@"automix.mode", @"automix.transition_uri", @"audio.fade_overlap", @"audio.fade_out_start_time",
                            @"audio.fade_out_duration", @"media.stop_position", @"audio.speed_automation"]) {
        id value = details[key];
        if ([value isKindOfClass:NSString.class] || [value isKindOfClass:NSNumber.class]) [lines addObject:[NSString stringWithFormat:@"%@: %@", key, value]];
    }
    if (lines.count == before) [lines addObject:@"Spotify has supplied no transition metadata for this song."];
    NSString *curFeat = SGAutoMixTrackFeatureLine(get(state, @"track"));
    NSArray *future = get(state, @"future");
    id nextTrack = [future isKindOfClass:NSArray.class] ? future.firstObject : nil;
    NSString *nextFeat = SGAutoMixTrackFeatureLine(nextTrack);
    NSString *pairDiag = SGAutoMixPairDiagnostics(get(state, @"track"), nextTrack);
    if (curFeat.length || nextFeat.length || pairDiag.length) {
        [lines addObject:@"\nAcoustic features:"];
        if (curFeat.length) [lines addObject:[NSString stringWithFormat:@"Current: %@", curFeat]];
        if (nextFeat.length) [lines addObject:[NSString stringWithFormat:@"Next: %@", nextFeat]];
        if (pairDiag.length) [lines addObject:pairDiag];
    }
    [lines addObject:SGAutoMixEchoOutDSPStatus()];
    [lines addObject:SGAutoMixTelemetryDetailsBlock()];
    return [lines componentsJoinedByString:@"\n"];
}

static NSString *contextURI(id context) {
    for (NSString *sel in @[@"URI", @"uri", @"URL", @"url"]) {
        NSString *value = SGURIString(get(context, sel));
        if (value.length > 0) return value;
    }
    id pages = get(context, @"pages");
    if ([pages isKindOfClass:NSArray.class] && [pages count] > 0) {
        id firstPage = [pages firstObject];
        for (NSString *sel in @[@"pageURL", @"pageURI", @"URI", @"URL"]) {
            NSString *value = SGURIString(get(firstPage, sel));
            if (value.length > 0) return value;
        }
    }
    return nil;
}

// The request side, which nothing else reports on: whether Spotify was asked for a transition on a context
// at all, and where it could not be, why. Once per context and reason -- a play request is rebuilt often.
static void askedOnce(NSString *uri, NSString *what) {
    static NSMutableSet<NSString *> *logged;
    if (!logged) logged = [NSMutableSet set];
    NSString *mark = [NSString stringWithFormat:@"%@ %@", uri.length ? uri : @"(no context)", what];
    if ([logged containsObject:mark]) return;
    [logged addObject:mark];
    SGLog(@"automix: %@", mark);
}

id SGAutoMixCopyContext(id context) {
    if (!SGAutoMixEnabled()) return context;
    NSString *uri = contextURI(context);
    if (![context conformsToProtocol:@protocol(NSCopying)]
        || ![context respondsToSelector:NSSelectorFromString(@"metadata")]
        || ![context respondsToSelector:NSSelectorFromString(@"setMetadata:")]) {
        askedOnce(uri, [NSString stringWithFormat:@"cannot ask for a transition, %@ carries no context metadata",
                        NSStringFromClass(object_getClass(context))]);
        return context;
    }
    @try {
        if (!uri.length) {
            askedOnce(nil, @"cannot ask for a transition, the context has no URI");
            return context;
        }
        NSDictionary *patched = SGAutoMixContextMetadata(uri, get(context, @"metadata"));
        if (!patched) return context;
        id copy = [context copy];
        if (!copy || copy == context) {
            askedOnce(uri, @"cannot ask for a transition, the context does not copy");
            return context;
        }
        ((void (*)(id, SEL, id))objc_msgSend)(copy, NSSelectorFromString(@"setMetadata:"), [patched mutableCopy]);
        askedOnce(uri, @"asked for a transition");
        return copy;
    } @catch (NSException *exception) {
        SGLog(@"automix: context left unchanged: %@", exception.reason);
        return context;
    }
}

id SGAutoMixCopyRequest(id request, BOOL nested) {
    if (!SGAutoMixEnabled() || ![request conformsToProtocol:@protocol(NSCopying)]) return request;
    @try {
        id owner = nested ? get(request, @"preparePlayRequest") : request;
        id context = get(owner, @"context");
        id changed = SGAutoMixCopyContext(context);
        if (!context || changed == context) return request;
        id copy = [request copy];
        if (!copy || copy == request) return request;
        id copiedOwner = nested ? get(copy, @"preparePlayRequest") : copy;
        if (!copiedOwner || copiedOwner == owner || ![copiedOwner respondsToSelector:NSSelectorFromString(@"setContext:")]) {
            askedOnce(nil, [NSString stringWithFormat:@"the transition was dropped, %@ cannot carry a patched context",
                            NSStringFromClass(object_getClass(request))]);
            return request;
        }
        ((void (*)(id, SEL, id))objc_msgSend)(copiedOwner, NSSelectorFromString(@"setContext:"), changed);
        return copy;
    } @catch (NSException *exception) {
        SGLog(@"automix: request left unchanged: %@", exception.reason);
        return request;
    }
}
