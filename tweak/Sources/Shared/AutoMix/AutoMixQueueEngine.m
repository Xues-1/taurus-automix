#import "AutoMixQueueEngine.h"
#import "AutoMix.h"
#import "AutoMixMetadataProvider.h"
#import "Core/SGLog.h"
#import "Shared/Player/PlayerState.h"
#import <objc/message.h>
#include <math.h>

@implementation SGAutoMixEngineResult
@end

static const NSUInteger kMaxOptimizeWindow = 40;
static const double kMixableThreshold = 0.58;
static const double kMinPlaylistMixableRatio = 0.35;

static id safeGet(id obj, NSString *name) {
    if (!obj) return nil;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static NSArray *buildGreedyAndTwoOptOrder(SGAutoMixTrackFeatures *anchor, NSArray *tracks,
                                          NSDictionary<NSString *, SGAutoMixTrackFeatures *> *featMap) {
    NSUInteger n = tracks.count;
    if (n <= 1) return tracks;

    NSMutableArray *remaining = [tracks mutableCopy];
    NSMutableArray *ordered = [NSMutableArray arrayWithCapacity:n];
    SGAutoMixTrackFeatures *curr = anchor;

    while (remaining.count > 0) {
        NSUInteger bestIdx = 0;
        double bestScore = -1.0;
        for (NSUInteger i = 0; i < remaining.count; i++) {
            NSString *uri = SGURIString(safeGet(remaining[i], @"URI"));
            SGAutoMixTrackFeatures *cand = uri ? featMap[uri] : nil;
            double score = SGAutoMixPairCompatibilityScore(curr, cand, NULL);
            if (score > bestScore) {
                bestScore = score;
                bestIdx = i;
            }
        }
        id chosen = remaining[bestIdx];
        [ordered addObject:chosen];
        [remaining removeObjectAtIndex:bestIdx];
        NSString *chosenURI = SGURIString(safeGet(chosen, @"URI"));
        curr = chosenURI ? featMap[chosenURI] : nil;
    }

    if (n >= 4) {
        for (int pass = 0; pass < 2; pass++) {
            BOOL improved = NO;
            for (NSUInteger i = 0; i + 2 < n; i++) {
                SGAutoMixTrackFeatures *aPrev = (i == 0) ? anchor : featMap[SGURIString(safeGet(ordered[i - 1], @"URI")) ?: @""];
                SGAutoMixTrackFeatures *a = featMap[SGURIString(safeGet(ordered[i], @"URI")) ?: @""];
                SGAutoMixTrackFeatures *b = featMap[SGURIString(safeGet(ordered[i + 1], @"URI")) ?: @""];
                SGAutoMixTrackFeatures *bNext = featMap[SGURIString(safeGet(ordered[i + 2], @"URI")) ?: @""];

                double before = SGAutoMixPairCompatibilityScore(aPrev, a, NULL)
                              + SGAutoMixPairCompatibilityScore(a, b, NULL)
                              + SGAutoMixPairCompatibilityScore(b, bNext, NULL);
                double after = SGAutoMixPairCompatibilityScore(aPrev, b, NULL)
                             + SGAutoMixPairCompatibilityScore(b, a, NULL)
                             + SGAutoMixPairCompatibilityScore(a, bNext, NULL);
                if (after > before + 0.04) {
                    [ordered exchangeObjectAtIndex:i withObjectAtIndex:i + 1];
                    improved = YES;
                }
            }
            if (!improved) break;
        }
    }
    return ordered;
}

static void computeMetrics(SGAutoMixTrackFeatures *anchor, NSArray *tracks,
                           NSDictionary<NSString *, SGAutoMixTrackFeatures *> *featMap,
                           double *outMixableRatio, double *outAvgScore, BOOL *outAnySignal,
                           NSUInteger *outOctaveFoldedPairs) {
    NSUInteger pairs = 0, mixable = 0, foldedPairs = 0;
    double scoreSum = 0.0;
    BOOL anySignal = NO;
    SGAutoMixTrackFeatures *prev = anchor;
    for (id tr in tracks) {
        NSString *uri = SGURIString(safeGet(tr, @"URI"));
        SGAutoMixTrackFeatures *cur = uri ? featMap[uri] : nil;
        if (prev && cur) {
            BOOL sig = NO;
            double s = SGAutoMixPairCompatibilityScore(prev, cur, &sig);
            double fold = 1.0;
            double delta = SGAutoMixEffectiveTempoDelta(prev.fadeOutTempoBPM, cur.fadeInTempoBPM, &fold, NULL);
            if (isfinite(delta) && fabs(fold - 1.0) > 0.01) foldedPairs++;
            if (sig) anySignal = YES;
            if (s >= kMixableThreshold) mixable++;
            scoreSum += s;
            pairs++;
        }
        prev = cur;
    }
    if (outMixableRatio) *outMixableRatio = pairs > 0 ? (double)mixable / (double)pairs : 0.0;
    if (outAvgScore) *outAvgScore = pairs > 0 ? scoreSum / (double)pairs : 0.0;
    if (outAnySignal) *outAnySignal = anySignal;
    if (outOctaveFoldedPairs) *outOctaveFoldedPairs = foldedPairs;
}

void SGAutoMixEngineComputeOrder(id currentTrack, NSArray *futureTracks, BOOL preserveHandQueue,
                                 void (^completion)(SGAutoMixEngineResult *result)) {
    if (!completion) return;
    SGAutoMixEngineResult *res = [SGAutoMixEngineResult new];

    if (![futureTracks isKindOfClass:NSArray.class] || futureTracks.count == 0) {
        res.status = SGAutoMixPreflightUnavailable;
        res.summary = @"Queue is empty";
        res.shortSummary = @"Empty queue";
        completion(res);
        return;
    }

    NSMutableArray *handQueued = [NSMutableArray array];
    NSMutableArray *contextWindow = [NSMutableArray array];
    NSMutableArray *tail = [NSMutableArray array];

    for (id track in futureTracks) {
        NSString *uri = SGURIString(safeGet(track, @"URI"));
        NSString *provider = safeGet(track, @"provider");
        if (preserveHandQueue && [provider isKindOfClass:NSString.class] && [provider isEqualToString:@"queue"] && contextWindow.count == 0) {
            [handQueued addObject:track];
        } else if (contextWindow.count < kMaxOptimizeWindow) {
            if (SGAutoMixTrackAllowed(uri, provider)) {
                [contextWindow addObject:track];
            } else {
                [tail addObject:track];
            }
        } else {
            [tail addObject:track];
        }
    }

    res.totalTracksEvaluated = contextWindow.count;
    if (contextWindow.count < 3) {
        res.status = SGAutoMixPreflightInsufficientTracks;
        res.reorderedTracks = futureTracks;
        res.summary = [NSString stringWithFormat:@"Only %lu upcoming songs (need 3+)", (unsigned long)contextWindow.count];
        res.shortSummary = [NSString stringWithFormat:@"%lu tracks (<3)", (unsigned long)contextWindow.count];
        completion(res);
        return;
    }

    NSMutableArray *toPrefetch = [NSMutableArray arrayWithCapacity:contextWindow.count + 2];
    if (currentTrack) [toPrefetch addObject:currentTrack];
    [toPrefetch addObjectsFromArray:handQueued];
    [toPrefetch addObjectsFromArray:contextWindow];

    SGAutoMixPrefetchFeaturesForTracks(toPrefetch, ^(NSUInteger totalResolved, NSUInteger reccoCount, NSUInteger deezerCount, NSUInteger cacheCount) {
        NSMutableDictionary<NSString *, SGAutoMixTrackFeatures *> *featMap = [NSMutableDictionary dictionary];
        if (currentTrack) {
            SGAutoMixTrackFeatures *f = SGAutoMixFeaturesForTrack(currentTrack);
            if (f.uri.length) featMap[f.uri] = f;
        }
        for (id tr in handQueued) {
            SGAutoMixTrackFeatures *f = SGAutoMixFeaturesForTrack(tr);
            if (f.uri.length) featMap[f.uri] = f;
        }
        for (id tr in contextWindow) {
            SGAutoMixTrackFeatures *f = SGAutoMixFeaturesForTrack(tr);
            if (f.uri.length) featMap[f.uri] = f;
        }

        id anchorObj = handQueued.lastObject ?: currentTrack;
        NSString *anchorURI = SGURIString(safeGet(anchorObj, @"URI"));
        SGAutoMixTrackFeatures *anchorFeat = anchorURI ? featMap[anchorURI] : nil;

        double baseMix = 0.0, baseAvg = 0.0;
        BOOL hasSig = NO;
        computeMetrics(anchorFeat, contextWindow, featMap, &baseMix, &baseAvg, &hasSig, NULL);

        res.baselineMixableRatio = baseMix;
        res.hasAcousticSignals = hasSig;
        res.sourceBreakdown = [NSString stringWithFormat:@"%lu ReccoBeats · %lu Deezer · %lu cached",
                               (unsigned long)reccoCount, (unsigned long)deezerCount, (unsigned long)cacheCount];

        if (!hasSig) {
            res.status = SGAutoMixPreflightReady;
            res.reorderedTracks = futureTracks;
            res.orderChanged = NO;
            res.summary = [NSString stringWithFormat:@"%lu tracks · no BPM data", (unsigned long)contextWindow.count];
            res.shortSummary = @"No BPM data";
            completion(res);
            return;
        }

        NSArray *optimizedWindow = buildGreedyAndTwoOptOrder(anchorFeat, contextWindow, featMap);
        double optMix = 0.0, optAvg = 0.0;
        NSUInteger foldedPairs = 0;
        computeMetrics(anchorFeat, optimizedWindow, featMap, &optMix, &optAvg, NULL, &foldedPairs);
        if (foldedPairs > 0) {
            res.sourceBreakdown = [NSString stringWithFormat:@"%@ · %lu octave-folded",
                                   res.sourceBreakdown, (unsigned long)foldedPairs];
        }

        res.optimizedMixableRatio = optMix;
        res.averagePairScore = optAvg;

        if (optMix < kMinPlaylistMixableRatio) {
            res.status = SGAutoMixPreflightLowMixability;
            res.reorderedTracks = futureTracks;
            res.orderChanged = NO;
            res.summary = [NSString stringWithFormat:@"Low BPM/key compatibility (%.0f%%)", optMix * 100.0];
            res.shortSummary = [NSString stringWithFormat:@"Low mixability (%.0f%%)", optMix * 100.0];
            completion(res);
            return;
        }

        BOOL changed = NO;
        for (NSUInteger i = 0; i < contextWindow.count; i++) {
            NSString *u1 = SGURIString(safeGet(contextWindow[i], @"URI"));
            NSString *u2 = SGURIString(safeGet(optimizedWindow[i], @"URI"));
            if (![u1 isEqualToString:u2]) {
                changed = YES;
                break;
            }
        }

        NSMutableArray *finalQueue = [NSMutableArray arrayWithCapacity:futureTracks.count];
        [finalQueue addObjectsFromArray:handQueued];
        [finalQueue addObjectsFromArray:optimizedWindow];
        [finalQueue addObjectsFromArray:tail];

        res.status = SGAutoMixPreflightReady;
        res.reorderedTracks = finalQueue;
        res.orderChanged = changed;
        res.summary = [NSString stringWithFormat:@"%lu tracks · %.0f%% mixable", (unsigned long)contextWindow.count, optMix * 100.0];
        res.shortSummary = [NSString stringWithFormat:@"%lu tracks · %.0f%% mix", (unsigned long)contextWindow.count, optMix * 100.0];
        completion(res);
    });
}
