#import "AutoMixTempoEngine.h"
#import "AutoMix.h"
#import "AutoMixDSP.h"
#import "AutoMixMetadataProvider.h"
#import "Core/SGLog.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/SpeedPitch.h"
#import <objc/message.h>
#include <math.h>

typedef NS_ENUM(NSInteger, SGTempoPhase) {
    SGTempoPhaseIdle = 0,
    SGTempoPhaseWarmup,
    SGTempoPhaseSoloOutroRamp,
    SGTempoPhaseOverlapHold,
    SGTempoPhaseIntroSettle
};

static SGTempoPhase sg_phase = SGTempoPhaseIdle;
static NSTimer *sg_timer = nil;
static NSTimeInterval sg_timerInterval = 0;

static double sg_baseSpeed = 1.0;
static double sg_lastCommandedSpeed = 1.0;
static double sg_settleStartSpeed = 1.0;
static double sg_outTargetRatio = 1.0;
static double sg_inStartRatio = 1.0;
static double sg_midBPM = 0.0;
static double sg_bpmA = 0.0;
static double sg_bpmB = 0.0;
static NSInteger sg_blendSecs = 5;
static BOOL sg_pairTempoLocked = NO;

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

static double smoothstepCubic(double t) {
    if (t <= 0.0) return 0.0;
    if (t >= 1.0) return 1.0;
    return t * t * (3.0 - 2.0 * t);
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
    sg_pairTempoLocked = NO;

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
        sg_pairTempoLocked = YES;
        sg_blendSecs = SGAutoMixAdaptiveBlendSeconds(track, nextTrack, SGAutoMixBlendSeconds(), NULL);
        sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: locked (%.0f BPM)", bpmA];
        return;
    }

    if (delta > 0.12) {
        sg_bpmA = bpmA;
        sg_bpmB = bpmB;
        sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: skipped (%.1f%% BPM gap > 12%%)", delta * 100.0];
        SGLog(@"automix tempo: skipped (%.1f%% BPM gap > 12%%: %.0f vs %.0f)", delta * 100.0, bpmA, bpmB);
        return;
    }

    double mid = sqrt(bpmA * bpmB);
    double outR = MAX(0.90, MIN(1.10, mid / bpmA));
    double inR = MAX(0.90, MIN(1.10, mid / bpmB));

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

static void updateDSPChoreography(double remaining, double blendSecs, double rampDur, SGTempoPhase phase, double introElapsed) {
    if (!SGAutoMixTransitionDSPEnabled()) {
        SGAutoMixDSPUpdate(NO, 0.0f, 0.0f, 0.0f, 0.50f, NO);
        return;
    }
    double beatSec = (sg_bpmA > 0) ? MAX(0.30, MIN(1.00, 60.0 / sg_bpmA)) : 0.50;
    if (phase == SGTempoPhaseIntroSettle) {
        float darkness = (introElapsed < 1.5) ? (float)(0.75 * (1.0 - smoothstepCubic(introElapsed / 1.5))) : 0.0f;
        BOOL loud = (introElapsed < 2.5);
        SGAutoMixDSPUpdate(darkness > 0.005f || loud, darkness, 0.0f, 0.0f, (float)beatSec, loud);
        return;
    }
    if (!isfinite(remaining) || remaining < 0.0) {
        SGAutoMixDSPUpdate(NO, 0.0f, 0.0f, 0.0f, (float)beatSec, NO);
        return;
    }
    if (remaining <= blendSecs) {
        double u = MIN(1.0, MAX(0.0, (blendSecs - remaining) / MAX(0.5, blendSecs)));
        float darkness = (float)(0.75 + 0.10 * sin(M_PI * u));
        float bassDip = (float)sin(M_PI * u);
        SGAutoMixDSPUpdate(YES, darkness, bassDip, 0.0f, (float)beatSec, YES);
        return;
    }
    if (remaining <= blendSecs + rampDur) {
        double intoRamp = (blendSecs + rampDur) - remaining;
        double t = MIN(1.0, MAX(0.0, intoRamp / MAX(0.5, rampDur)));
        float darkness = (float)(0.75 * smoothstepCubic(t));
        float echoWindow = (float)(2.5 * beatSec);
        float echoSend = 0.0f;
        if (sg_bpmA > 0 && remaining <= blendSecs + echoWindow) {
            double et = MIN(1.0, MAX(0.0, (blendSecs + echoWindow - remaining) / echoWindow));
            echoSend = (float)smoothstepCubic(et);
        }
        SGAutoMixDSPUpdate(YES, darkness, 0.0f, echoSend, (float)beatSec, NO);
        return;
    }
    SGAutoMixDSPUpdate(NO, 0.0f, 0.0f, 0.0f, (float)beatSec, NO);
}

static void stepDSP(SPTPlayerState *state) {
    BOOL dspEnabled = SGAutoMixEnabled() && SGAutoMixUsesBeatMatching() && SGAutoMixTransitionDSPEnabled();
    SGAutoMixDSPSetEnabled(dspEnabled);

    if (!SGAutoMixEnabled() || !SGAutoMixUsesBeatMatching() ||
        (!SGAutoMixTempoSyncEnabled() && !SGAutoMixTransitionDSPEnabled())) {
        SGAutoMixTempoEngineReset();
        return;
    }

    if (!state || state.isPaused || !state.isPlaying) {
        restoreBaseSpeed();
        updateDSPChoreography(NAN, 0, 0, SGTempoPhaseIdle, 0);
        stopTimer();
        return;
    }

    // Yield immediately if user manually moved SpeedPitch slider while ramping
    if (sg_phase != SGTempoPhaseIdle && fabs(SGPlayerSpeed() - sg_lastCommandedSpeed) > 0.015) {
        sg_baseSpeed = SGPlayerSpeed();
        sg_phase = SGTempoPhaseIdle;
        stopTimer();
        updateDSPChoreography(NAN, 0, 0, SGTempoPhaseIdle, 0);
        sg_statusLine = @"DSP Tempo-Sync: yielded to manual speed";
        return;
    }

    if (sg_phase == SGTempoPhaseIntroSettle) {
        CFAbsoluteTime elapsed = CFAbsoluteTimeGetCurrent() - sg_settleStartTime;
        const double holdSecs = 0.8;
        const double rampSecs = 6.48; // automix-engine TEMPO_RELEASE_SECONDS
        updateDSPChoreography(NAN, 0, 0, SGTempoPhaseIntroSettle, elapsed);
        if (elapsed < holdSecs) {
            if (SGAutoMixTempoSyncEnabled() && SGPlayerSpeedAllowed() && !SGPlayerPitchFollowsSpeed()) {
                setCommandedSpeed(sg_settleStartSpeed);
            }
            sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: locking %.3fx", sg_settleStartSpeed];
            scheduleTimer(0.066);
            return;
        }
        double t = (elapsed - holdSecs) / rampSecs;
        if (t < 1.0) {
            double e = smoothstepCubic(t);
            double speed = sg_settleStartSpeed + (sg_baseSpeed - sg_settleStartSpeed) * e;
            if (SGAutoMixTempoSyncEnabled() && SGPlayerSpeedAllowed() && !SGPlayerPitchFollowsSpeed()) {
                setCommandedSpeed(speed);
            }
            sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: gliding %.3fx", speed];
            scheduleTimer(0.066);
            return;
        }
        restoreBaseSpeed();
        updateDSPChoreography(NAN, 0, 0, SGTempoPhaseIdle, 0);
        id track = safeProp(state, @"track");
        id future = safeProp(state, @"future");
        id nextTrack = [future isKindOfClass:NSArray.class] ? [(NSArray *)future firstObject] : nil;
        computePlanForCurrentPair(track, nextTrack);
        scheduleTimer(1.0);
        return;
    }

    double duration = state.duration;
    double pos = livePosition(state);
    NSInteger activeBlend = sg_midBPM > 0 ? sg_blendSecs : SGAutoMixBlendSeconds();
    double rampDur = MIN(6.0, MAX(3.0, activeBlend * 0.75));
    if (!isfinite(duration) || !isfinite(pos) || duration <= activeBlend + rampDur + 2.0) {
        updateDSPChoreography(NAN, activeBlend, rampDur, SGTempoPhaseIdle, 0);
        return;
    }
    double remaining = duration - pos;
    updateDSPChoreography(remaining, activeBlend, rampDur, sg_phase, 0);

    BOOL speedReady = SGAutoMixTempoSyncEnabled() && SGPlayerSpeedAllowed() && !SGPlayerPitchFollowsSpeed() && sg_midBPM > 0;
    if (!speedReady) {
        if (SGPlayerPitchFollowsSpeed()) {
            sg_statusLine = @"DSP Tempo-Sync: disabled while Pitch Follows Speed is on";
        }
        if (dspEnabled) {
            scheduleTimer(remaining > 25.0 ? 1.5 : (remaining <= activeBlend + rampDur + 2.0 ? 0.066 : 0.5));
        } else {
            stopTimer();
        }
        return;
    }

    // Locked-BPM pairs don't need time-stretching, only credit DSP when they actually reach the blend window
    if (sg_pairTempoLocked) {
        if (remaining <= activeBlend + 1.0 && remaining >= 0.0 && sg_currentURI.length) {
            sg_engagedOutgoingURI = [sg_currentURI copy];
        }
        scheduleTimer(remaining > 25.0 ? 1.5 : (remaining <= activeBlend + rampDur + 2.0 ? 0.066 : 0.5));
        return;
    }

    if (fabs(sg_outTargetRatio - 1.0) < 0.001) {
        scheduleTimer(remaining > 25.0 ? 1.5 : (dspEnabled && remaining <= activeBlend + rampDur + 2.0 ? 0.066 : 0.5));
        return;
    }

    // If user sought backwards out of the solo ramp window, restore cleanly
    if ((sg_phase == SGTempoPhaseSoloOutroRamp || sg_phase == SGTempoPhaseOverlapHold) && remaining > activeBlend + rampDur + 3.0) {
        restoreBaseSpeed();
        scheduleTimer(1.0);
        return;
    }

    // Phase 1b: Overlap hold during crossfade (keep constant matched speed across handover)
    if (remaining <= activeBlend && remaining >= 0.0) {
        if (sg_phase == SGTempoPhaseIdle) sg_baseSpeed = SGPlayerSpeed();
        sg_phase = SGTempoPhaseOverlapHold;
        if (sg_currentURI.length) sg_engagedOutgoingURI = [sg_currentURI copy];
        double targetSpeed = sg_baseSpeed * sg_outTargetRatio;
        setCommandedSpeed(targetSpeed);
        sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: blended %.3fx", sg_outTargetRatio];
        scheduleTimer(0.066);
        return;
    }

    // Phase 1a: Solo outro ramp BEFORE crossfade starts
    if (remaining <= activeBlend + rampDur && remaining > activeBlend) {
        BOOL entering = (sg_phase != SGTempoPhaseSoloOutroRamp);
        if (sg_phase == SGTempoPhaseIdle) sg_baseSpeed = SGPlayerSpeed();
        sg_phase = SGTempoPhaseSoloOutroRamp;
        if (entering) {
            SGLog(@"automix tempo: solo outro ramp %.0f -> %.1f -> %.0f BPM (target %.3fx over %.1fs)",
                  sg_bpmA, sg_midBPM, sg_bpmB, sg_outTargetRatio, rampDur);
        }
        if (sg_currentURI.length) sg_engagedOutgoingURI = [sg_currentURI copy];

        double intoRamp = (activeBlend + rampDur) - remaining;
        double t = MIN(1.0, MAX(0.0, intoRamp / rampDur));
        double e = smoothstepCubic(t);
        double ratio = 1.0 + (sg_outTargetRatio - 1.0) * e;
        setCommandedSpeed(sg_baseSpeed * ratio);
        sg_statusLine = [NSString stringWithFormat:@"DSP Tempo-Sync: ramping %.3fx", ratio];
        scheduleTimer(0.066);
        return;
    }

    // Pre-warm SGTimePitch 2.0s before solo ramp starts
    if (remaining <= activeBlend + rampDur + 2.0 && remaining > activeBlend + rampDur) {
        if (sg_phase == SGTempoPhaseIdle) {
            sg_baseSpeed = SGPlayerSpeed();
            sg_phase = SGTempoPhaseWarmup;
            setCommandedSpeed(sg_baseSpeed * 1.001);
        }
        scheduleTimer(0.066);
        return;
    }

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

    if (!SGAutoMixEnabled() || !SGAutoMixUsesBeatMatching() ||
        (!SGAutoMixTempoSyncEnabled() && !SGAutoMixTransitionDSPEnabled()) || !SGAutoMixContextAllowed(ctxURI)) {
        SGAutoMixTempoEngineReset();
        return;
    }

    BOOL trackChanged = trackURI.length && ![trackURI isEqualToString:sg_currentURI];
    if (trackChanged) {
        BOOL matchedExpected = sg_expectedNextURI.length && [trackURI isEqualToString:sg_expectedNextURI];
        BOOL hadActiveRamp = matchedExpected && (sg_phase == SGTempoPhaseSoloOutroRamp || sg_phase == SGTempoPhaseOverlapHold);

        sg_currentURI = [trackURI copy];
        sg_expectedNextURI = [nextURI copy];
        sg_lastEngagedSummaryURI = matchedExpected ? [sg_engagedOutgoingURI copy] : nil;
        sg_engagedOutgoingURI = nil;

        if (hadActiveRamp) {
            sg_phase = SGTempoPhaseIntroSettle;
            sg_settleStartTime = CFAbsoluteTimeGetCurrent();
            sg_settleStartSpeed = sg_lastCommandedSpeed;
            SGLog(@"automix tempo: intro settle from %.3fx -> %.3fx", sg_settleStartSpeed, sg_baseSpeed);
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
    SGAutoMixDSPReset();
    sg_engagedOutgoingURI = nil;
    sg_pairTempoLocked = NO;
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
