#import "AutoMixTempoEngine.h"
#import "AutoMix.h"
#import "AutoMixMetadataProvider.h"
#import "Core/SGLog.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SpeedPitch.h"
#import <objc/message.h>
#include <math.h>

typedef NS_ENUM(NSInteger, SGTempoPhase) {
    SGTempoPhaseIdle = 0,
    SGTempoPhaseWarmup,
    SGTempoPhaseOutroRamp,
    SGTempoPhaseIntroSettle
};

static SGTempoPhase sg_phase = SGTempoPhaseIdle;
static NSTimer *sg_timer = nil;
static NSTimeInterval sg_timerInterval = 0;

static double sg_baseSpeed = 1.0;
static double sg_lastCommandedSpeed = 1.0;
static double sg_outTargetRatio = 1.0;
static double sg_inStartRatio = 1.0;
static double sg_midBPM = 0.0;
static double sg_bpmA = 0.0;
static double sg_bpmB = 0.0;
static NSInteger sg_blendSecs = 5;

static NSString *sg_currentURI = nil;
static NSString *sg_expectedNextURI = nil;
static NSString *sg_engagedOutgoingURI = nil;
static NSString *sg_lastEngagedSummaryURI = nil;
static CFAbsoluteTime sg_settleStartTime = 0;
static NSString *sg_statusLine = @"DSP Tempo-Sync: idle";

static id safeProp(id obj, NSString *name) {
    if (!obj) return nil;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static double smoothstepCosine(double t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    return 0.5 * (1.0 - cos(M_PI * t));
}

static double effectiveNextBPM(double bpmA, double bpmB) {
    if (!isfinite(bpmA) || !isfinite(bpmB) || bpmA <= 0 || bpmB <= 0) return NAN;
    double cands[3] = { bpmB, bpmB * 0.5, bpmB * 2.0 };
    double best = bpmB;
    double bestDelta = fabs(bpmB - bpmA) / MAX(bpmB, bpmA);
    for (int i = 1; i < 3; i++) {
        double d = fabs(cands[i] - bpmA) / MAX(cands[i], bpmA);
        if (d < bestDelta) {
            bestDelta = d;
            best = cands[i];
        }
    }
    return best;
}

static void stopTimer(void) {
    [sg_timer invalidate];
    sg_timer = nil;
    sg_timerInterval = 0;
}

static void setCommandedSpeed(double speed) {
    if (!SGPlayerSpeedAllowed()) return;
    double clamped = MAX(0.5, MIN(2.0, speed));
    sg_lastCommandedSpeed = clamped;
    if (fabs(SGPlayerSpeed() - clamped) > 0.0005) {
        SGSetPlayerSpeed(clamped);
    }
}

static void restoreBaseSpeed(void) {
    if (sg_phase != SGTempoPhaseIdle && SGPlayerSpeedAllowed()) {
        if (fabs(SGPlayerSpeed() - sg_lastCommandedSpeed) <= 0.015) {
            SGSetPlayerSpeed(sg_baseSpeed);
        }
    }
    sg_phase = SGTempoPhaseIdle;
    sg_lastCommandedSpeed = sg_baseSpeed;
}

static void timerFired(NSTimer *timer);

static void scheduleTimer(NSTimeInterval interval) {
    if (sg_timer && fabs(sg_timerInterval - interval) < 0.01) return;
    stopTimer();
    sg_timerInterval = interval;
    sg_timer = [NSTimer scheduledTimerWithTimeInterval:interval repeats:YES block:^(NSTimer *t) {
        timerFired(t);
    }];
}

static double livePosition(SPTPlayerState *state) {
    if (!state) return NAN;
    return state.isPaused ? state.positionAsOfTimestamp : state.position;
}

static void computePlanForCurrentPair(id track, id nextTrack) {
    sg_outTargetRatio = 1.0;
    sg_inStartRatio = 1.0;
    sg_midBPM = 0.0;
    sg_bpmA = 0.0;
    sg_bpmB = 0.0;

    if (!track || !nextTrack) {
        sg_statusLine = @"DSP Tempo-Sync: waiting for next track";
        return;
    }

    SGAutoMixTrackFeatures *a = SGAutoMixFeaturesForTrack(track);
    SGAutoMixTrackFeatures *b = SGAutoMixFeaturesForTrack(nextTrack);
    double bpmA = a.fadeOutTempoBPM;
    double bpmB = effectiveNextBPM(bpmA, b.fadeInTempoBPM);
    if (!isfinite(bpmA) || !isfinite(bpmB) || bpmA <= 0 || bpmB <= 0) {
        sg_statusLine = @"DSP Tempo-Sync: no BPM for pair";
        return;
    }

    double delta = fabs(bpmB - bpmA) / MAX(bpmB, bpmA);
    if (delta <= 0.008) {
        sg_bpmA = bpmA;
        sg_bpmB = bpmB;
        sg_midBPM = bpmA;
        sg_engagedOutgoingURI = [a.uri copy];
        sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: locked (%.0f BPM)", bpmA];
        return;
    }

    if (delta > 0.08) {
        sg_bpmA = bpmA;
        sg_bpmB = bpmB;
        sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: skipped (%.1f%% BPM gap > 8%%)", delta * 100.0];
        return;
    }

    double mid = sqrt(bpmA * bpmB);
    double outR = MAX(0.92, MIN(1.08, mid / bpmA));
    double inR = MAX(0.92, MIN(1.08, mid / bpmB));

    sg_bpmA = bpmA;
    sg_bpmB = bpmB;
    sg_midBPM = mid;
    sg_outTargetRatio = outR;
    sg_inStartRatio = inR;
    sg_blendSecs = SGAutoMixAdaptiveBlendSeconds(track, nextTrack, SGAutoMixBlendSeconds(), NULL);

    double pctA = (outR - 1.0) * 100.0;
    double pctB = (inR - 1.0) * 100.0;
    sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: ready (%.0f → %.1f → %.0f BPM · %+.1f%% / %+.1f%%)",
                     bpmA, mid, bpmB, pctA, pctB];
}

static void stepDSP(SPTPlayerState *state) {
    if (!SGAutoMixEnabled() || !SGAutoMixUsesBeatMatching() || !SGAutoMixTempoSyncEnabled() ||
        !SGPlayerSpeedAllowed() || SGPlayerPitchFollowsSpeed()) {
        SGAutoMixTempoEngineReset();
        if (SGPlayerPitchFollowsSpeed()) {
            sg_statusLine = @"DSP Tempo-Sync: disabled while Pitch Follows Speed is on";
        }
        return;
    }

    if (!state || state.isPaused || !state.isPlaying) {
        restoreBaseSpeed();
        stopTimer();
        return;
    }

    // Yield immediately if user manually moved SpeedPitch slider while ramping
    if (sg_phase != SGTempoPhaseIdle && fabs(SGPlayerSpeed() - sg_lastCommandedSpeed) > 0.015) {
        sg_baseSpeed = SGPlayerSpeed();
        sg_phase = SGTempoPhaseIdle;
        stopTimer();
        sg_statusLine = @"DSP Tempo-Sync: yielded to manual speed";
        return;
    }

    if (sg_phase == SGTempoPhaseIntroSettle) {
        CFAbsoluteTime elapsed = CFAbsoluteTimeGetCurrent() - sg_settleStartTime;
        const double holdSecs = 0.8;
        const double rampSecs = 3.7;
        if (elapsed < holdSecs) {
            setCommandedSpeed(sg_baseSpeed * sg_inStartRatio);
            sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: settling %.3fx", sg_inStartRatio];
            scheduleTimer(0.066);
            return;
        }
        double t = (elapsed - holdSecs) / rampSecs;
        if (t < 1.0) {
            double e = smoothstepCosine(t);
            double ratio = sg_inStartRatio + (1.0 - sg_inStartRatio) * e;
            setCommandedSpeed(sg_baseSpeed * ratio);
            sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: settling %.3fx", ratio];
            scheduleTimer(0.066);
            return;
        }
        restoreBaseSpeed();
        scheduleTimer(1.0);
        return;
    }

    if (sg_midBPM <= 0 || fabs(sg_outTargetRatio - 1.0) < 0.001) {
        stopTimer();
        return;
    }

    double duration = state.duration;
    double pos = livePosition(state);
    if (!isfinite(duration) || !isfinite(pos) || duration <= sg_blendSecs + 4.0) {
        return;
    }
    double remaining = duration - pos;

    // If user sought backwards out of the outro window, restore cleanly
    if (sg_phase == SGTempoPhaseOutroRamp && remaining > sg_blendSecs + 4.0) {
        restoreBaseSpeed();
        scheduleTimer(1.0);
        return;
    }

    if (remaining <= sg_blendSecs && remaining >= 0.0) {
        if (sg_phase == SGTempoPhaseIdle) {
            sg_baseSpeed = SGPlayerSpeed();
        }
        sg_phase = SGTempoPhaseOutroRamp;
        if (sg_currentURI.length) sg_engagedOutgoingURI = [sg_currentURI copy];

        double rampDur = MAX(1.5, sg_blendSecs * 0.75);
        double intoFade = sg_blendSecs - remaining;
        double t = MIN(1.0, MAX(0.0, intoFade / rampDur));
        double e = smoothstepCosine(t);
        double ratio = 1.0 + (sg_outTargetRatio - 1.0) * e;
        setCommandedSpeed(sg_baseSpeed * ratio);
        sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: ramping %.3fx", ratio];
        scheduleTimer(0.066);
        return;
    }

    if (remaining <= sg_blendSecs + 2.0 && remaining > sg_blendSecs) {
        if (sg_phase == SGTempoPhaseIdle) {
            sg_baseSpeed = SGPlayerSpeed();
            sg_phase = SGTempoPhaseWarmup;
            setCommandedSpeed(sg_baseSpeed * 1.001);
        }
        scheduleTimer(0.066);
        return;
    }

    // Waiting for outro window
    if (sg_phase != SGTempoPhaseIdle) restoreBaseSpeed();
    scheduleTimer(remaining > 25.0 ? 1.5 : 0.5);
}

static void timerFired(NSTimer *timer) {
    id<SPTPlayer> player = SGActivePlayer();
    SPTPlayerState *state = (player && [player respondsToSelector:@selector(state)]) ? [player state] : SGPlayerState();
    stepDSP(state);
}

void SGAutoMixTempoEngineTickState(id state) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGAutoMixTempoEngineTickState(state); });
        return;
    }
    SPTPlayerState *st = [state isKindOfClass:NSClassFromString(@"SPTPlayerState")] ? state : SGPlayerState();
    if (!st) return;

    NSString *ctxURI = SGURIString(safeProp(st, @"contextURI"));
    id track = safeProp(st, @"track");
    NSString *trackURI = SGURIString(safeProp(track, @"URI"));
    id future = safeProp(st, @"future");
    id nextTrack = [future isKindOfClass:NSArray.class] ? [(NSArray *)future firstObject] : nil;
    NSString *nextURI = SGURIString(safeProp(nextTrack, @"URI"));

    if (!SGAutoMixEnabled() || !SGAutoMixUsesBeatMatching() || !SGAutoMixTempoSyncEnabled() || !SGAutoMixContextAllowed(ctxURI)) {
        SGAutoMixTempoEngineReset();
        return;
    }

    BOOL trackChanged = trackURI.length && ![trackURI isEqualToString:sg_currentURI];
    if (trackChanged) {
        BOOL matchedExpected = sg_expectedNextURI.length && [trackURI isEqualToString:sg_expectedNextURI];
        BOOL hadOutroRamp = matchedExpected && fabs(sg_inStartRatio - 1.0) >= 0.001 && sg_phase == SGTempoPhaseOutroRamp;

        sg_currentURI = [trackURI copy];
        sg_expectedNextURI = [nextURI copy];
        sg_lastEngagedSummaryURI = [sg_engagedOutgoingURI copy];
        sg_engagedOutgoingURI = nil;

        if (hadOutroRamp) {
            sg_phase = SGTempoPhaseIntroSettle;
            sg_settleStartTime = CFAbsoluteTimeGetCurrent();
            setCommandedSpeed(sg_baseSpeed * sg_inStartRatio);
            // Precompute next pair while settling
            SGAutoMixTrackFeatures *a = SGAutoMixFeaturesForTrack(track);
            SGAutoMixTrackFeatures *b = nextTrack ? SGAutoMixFeaturesForTrack(nextTrack) : nil;
            if (a && b && isfinite(a.fadeOutTempoBPM) && isfinite(b.fadeInTempoBPM)) {
                sg_bpmA = a.fadeOutTempoBPM;
                sg_bpmB = effectiveNextBPM(sg_bpmA, b.fadeInTempoBPM);
            }
            stepDSP(st);
            return;
        } else {
            restoreBaseSpeed();
            computePlanForCurrentPair(track, nextTrack);
        }
    } else if (![nextURI isEqualToString:sg_expectedNextURI]) {
        sg_expectedNextURI = [nextURI copy];
        if (sg_phase != SGTempoPhaseIntroSettle) {
            computePlanForCurrentPair(track, nextTrack);
        }
    } else if (sg_midBPM <= 0 && nextTrack && sg_phase == SGTempoPhaseIdle) {
        computePlanForCurrentPair(track, nextTrack);
    }

    stepDSP(st);
}

void SGAutoMixTempoEngineReset(void) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGAutoMixTempoEngineReset(); });
        return;
    }
    stopTimer();
    restoreBaseSpeed();
    sg_engagedOutgoingURI = nil;
    sg_statusLine = @"DSP Tempo-Sync: idle";
}

BOOL SGAutoMixTempoEngineDidEngageForLastTransition(void) {
    BOOL hit = sg_lastEngagedSummaryURI.length > 0;
    sg_lastEngagedSummaryURI = nil;
    return hit;
}

NSString *SGAutoMixTempoEngineStatusLine(void) {
    return sg_statusLine;
}
