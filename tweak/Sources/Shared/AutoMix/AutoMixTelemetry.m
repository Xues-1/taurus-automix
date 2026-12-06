#import "AutoMixTelemetry.h"
#import "AutoMix.h"

static NSUInteger sg_autoMixCount = 0;
static NSUInteger sg_crossfadeCount = 0;
static NSString *sg_shuffleStatus = @"Not run yet";
static double sg_lastOptRatio = 0.0;
static BOOL sg_hasOptRatio = NO;

void SGAutoMixTelemetryRecordTransition(BOOL usedAutoMix) {
    if (usedAutoMix) sg_autoMixCount++;
    else sg_crossfadeCount++;
    [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixStatusDidChangeNotification object:nil];
}

void SGAutoMixTelemetryRecordShuffle(SGAutoMixEngineResult *result, BOOL applied) {
    if (!result) return;
    if (result.status == SGAutoMixPreflightReady) {
        sg_shuffleStatus = applied
            ? (result.summary ?: @"Queue optimized")
            : [NSString stringWithFormat:@"%@ (not applied)", result.summary ?: @"Ready"];
        sg_lastOptRatio = result.optimizedMixableRatio;
        sg_hasOptRatio = result.hasAcousticSignals;
    } else {
        sg_shuffleStatus = result.summary ?: @"Skipped";
        sg_hasOptRatio = NO;
    }
    [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixStatusDidChangeNotification object:nil];
}

NSString *SGAutoMixTelemetrySummary(void) {
    NSUInteger total = sg_autoMixCount + sg_crossfadeCount;
    if (total == 0) return @"No transitions yet";
    double pct = (double)sg_autoMixCount * 100.0 / (double)total;
    return [NSString stringWithFormat:@"%.0f%% AutoMix (%lu/%lu)",
            pct, (unsigned long)sg_autoMixCount, (unsigned long)total];
}

NSString *SGAutoMixTelemetryShuffleStatus(void) {
    return sg_shuffleStatus;
}

NSString *SGAutoMixTelemetryDetailsBlock(void) {
    NSMutableArray *lines = [NSMutableArray array];
    [lines addObject:@"\nSmart AutoMix Engine:"];
    [lines addObject:[NSString stringWithFormat:@"Session hit rate: %@", SGAutoMixTelemetrySummary()]];
    [lines addObject:[NSString stringWithFormat:@"Queue optimizer: %@", sg_shuffleStatus]];
    if (sg_hasOptRatio) {
        [lines addObject:[NSString stringWithFormat:@"Predicted mixable pairs: %.0f%%", sg_lastOptRatio * 100.0]];
    }
    return [lines componentsJoinedByString:@"\n"];
}
