#import "AutoMixTelemetry.h"
#import "AutoMix.h"

static NSUInteger sg_serverAutoMixCount = 0;
static NSUInteger sg_echoOutCount = 0;
static NSUInteger sg_barFadeCount = 0;
static NSString *sg_shortShuffleStatus = @"Not run yet";
static NSString *sg_fullShuffleStatus = @"Not run yet";
static NSString *sg_sourceBreakdown = nil;
static double sg_lastOptRatio = 0.0;
static BOOL sg_hasOptRatio = NO;

void SGAutoMixTelemetrySetShuffling(BOOL active) {
    if (active) {
        sg_shortShuffleStatus = @"Fetching BPM…";
        [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixStatusDidChangeNotification object:nil];
    } else if ([sg_shortShuffleStatus isEqualToString:@"Fetching BPM…"]) {
        sg_shortShuffleStatus = @"Timed out";
        [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixStatusDidChangeNotification object:nil];
    }
}

void SGAutoMixTelemetryRecordTransition(BOOL usedServerPlan, BOOL usedEchoOut) {
    if (usedServerPlan) sg_serverAutoMixCount++;
    else if (usedEchoOut) sg_echoOutCount++;
    else sg_barFadeCount++;
    [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixStatusDidChangeNotification object:nil];
}

void SGAutoMixTelemetryRecordShuffle(SGAutoMixEngineResult *result, BOOL applied, NSString *applyReason) {
    if (!result) return;
    sg_sourceBreakdown = result.sourceBreakdown;
    if (result.status == SGAutoMixPreflightReady) {
        sg_shortShuffleStatus = result.shortSummary ?: (applied ? @"Optimized" : @"Ready");
        NSString *tag = applied ? @"applied" : (applyReason.length ? applyReason : @"unchanged");
        sg_fullShuffleStatus = [NSString stringWithFormat:@"%@ (%@)", result.summary ?: @"Ready", tag];
        sg_lastOptRatio = result.optimizedMixableRatio;
        sg_hasOptRatio = result.hasAcousticSignals;
    } else {
        sg_shortShuffleStatus = result.shortSummary ?: @"Skipped";
        sg_fullShuffleStatus = result.summary ?: @"Skipped";
        sg_hasOptRatio = NO;
    }
    [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixStatusDidChangeNotification object:nil];
}

NSString *SGAutoMixTelemetrySummary(void) {
    NSUInteger smart = sg_serverAutoMixCount + sg_echoOutCount;
    NSUInteger total = smart + sg_barFadeCount;
    if (total == 0) return @"None yet";
    double pct = (double)(smart + sg_barFadeCount) * 100.0 / (double)total;
    return [NSString stringWithFormat:@"%.0f%% (%lu server · %lu fade · %lu echo)",
            pct, (unsigned long)sg_serverAutoMixCount, (unsigned long)sg_barFadeCount, (unsigned long)sg_echoOutCount];
}

NSString *SGAutoMixTelemetryShuffleStatus(void) {
    return sg_shortShuffleStatus;
}

NSString *SGAutoMixTelemetryDetailsBlock(void) {
    NSMutableArray *lines = [NSMutableArray array];
    [lines addObject:@"\nSmart AutoMix Engine:"];
    [lines addObject:[NSString stringWithFormat:@"Transitions: %lu Tier1 · %lu Tier3A · %lu Tier3B",
                      (unsigned long)sg_serverAutoMixCount,
                      (unsigned long)sg_barFadeCount,
                      (unsigned long)sg_echoOutCount]];
    [lines addObject:[NSString stringWithFormat:@"Queue optimizer: %@", sg_fullShuffleStatus]];
    if (sg_sourceBreakdown.length) {
        [lines addObject:[NSString stringWithFormat:@"Sources: %@", sg_sourceBreakdown]];
    }
    if (sg_hasOptRatio) {
        [lines addObject:[NSString stringWithFormat:@"Predicted mixable pairs: %.0f%%", sg_lastOptRatio * 100.0]];
    }
    return [lines componentsJoinedByString:@"\n"];
}
