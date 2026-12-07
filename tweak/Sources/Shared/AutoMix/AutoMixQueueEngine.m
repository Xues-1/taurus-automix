#import "AutoMixQueueEngine.h"
#import "AutoMixMetadataProvider.h"
#import "AutoMix.h"
#import "Shared/Player/PlayerState.h"
#import <objc/message.h>
#include <stdlib.h>

@implementation SGAutoMixEngineResult
@end

static dispatch_queue_t engineQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.spotifyglass.automix.engine", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static id safeProp(id obj, NSString *name) {
    if (!obj) return nil;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static double pairScore(SGAutoMixTrackFeatures *a, SGAutoMixTrackFeatures *b, BOOL *anySignal) {
    BOOL sig = NO;
    double s = SGAutoMixPairCompatibilityScore(a, b, &sig);
    if (sig && anySignal) *anySignal = YES;
    return s;
}

static double ratioForOrder(SGAutoMixTrackFeatures *anchor, NSArray<SGAutoMixTrackFeatures *> *feats,
                            const NSUInteger *order, NSUInteger count, double *outTotalScore) {
    if (count == 0) {
        if (outTotalScore) *outTotalScore = 0;
        return 0;
    }
    NSUInteger mixable = 0;
    double total = 0;
    SGAutoMixTrackFeatures *prev = anchor;
    NSUInteger pairs = 0;
    for (NSUInteger i = 0; i < count; i++) {
        SGAutoMixTrackFeatures *cur = feats[order[i]];
        if (prev) {
            BOOL sig = NO;
            double s = pairScore(prev, cur, &sig);
            total += s;
            if (s >= 0.50) mixable++;
            pairs++;
        }
        prev = cur;
    }
    if (outTotalScore) *outTotalScore = total;
    return pairs > 0 ? (double)mixable / (double)pairs : 0.0;
}

void SGAutoMixEngineComputeOrder(id currentTrack, NSArray *futureTracks, BOOL preserveHandQueue,
                                 void (^completion)(SGAutoMixEngineResult *result)) {
    if (!completion) return;
    NSArray *snapshot = [futureTracks isKindOfClass:NSArray.class] ? [futureTracks copy] : @[];

    dispatch_async(engineQueue(), ^{
        SGAutoMixEngineResult *res = [SGAutoMixEngineResult new];

        NSMutableArray *handQueued = [NSMutableArray array];
        NSMutableArray *eligible = [NSMutableArray array];
        NSMutableArray *untouched = [NSMutableArray array];

        for (id tr in snapshot) {
            NSString *uri = SGURIString(safeProp(tr, @"URI"));
            NSString *provider = safeProp(tr, @"provider");
            if (![provider isKindOfClass:NSString.class]) provider = @"";

            if (preserveHandQueue && [provider isEqualToString:@"queue"]) {
                [handQueued addObject:tr];
            } else if (SGAutoMixTrackAllowed(uri, provider)) {
                [eligible addObject:tr];
            } else {
                [untouched addObject:tr];
            }
        }

        res.eligibleCount = eligible.count;
        if (eligible.count < 3) {
            res.status = SGAutoMixPreflightInsufficientTracks;
            res.shortSummary = [NSString stringWithFormat:@"%lu tracks (< 3)", (unsigned long)eligible.count];
            res.summary = [NSString stringWithFormat:@"Too few eligible tracks (%lu < 3)", (unsigned long)eligible.count];
            res.userMessage = [NSString stringWithFormat:
                @"Smart AutoMix needs at least 3 upcoming eligible tracks to build beat-matched transitions (found %lu). "
                 "Switch to Crossfade for this queue, or keep playing.",
                (unsigned long)eligible.count];
            dispatch_async(dispatch_get_main_queue(), ^{ completion(res); });
            return;
        }

        NSUInteger windowCount = MIN((NSUInteger)50, eligible.count);
        NSArray *windowTracks = [eligible subarrayWithRange:NSMakeRange(0, windowCount)];
        NSArray *tailTracks = eligible.count > windowCount
            ? [eligible subarrayWithRange:NSMakeRange(windowCount, eligible.count - windowCount)]
            : @[];

        NSMutableArray *tracksToFetch = [NSMutableArray arrayWithCapacity:windowCount + 1];
        if (currentTrack) [tracksToFetch addObject:currentTrack];
        [tracksToFetch addObjectsFromArray:windowTracks];

        SGAutoMixPrefetchFeaturesForTracks(tracksToFetch, ^(NSUInteger totalResolved, NSUInteger reccoCount, NSUInteger deezerCount, NSUInteger cacheCount) {
            dispatch_async(engineQueue(), ^{
                SGAutoMixTrackFeatures *anchorFeat = currentTrack ? SGAutoMixFeaturesForTrack(currentTrack) : nil;
                NSMutableArray<SGAutoMixTrackFeatures *> *feats = [NSMutableArray arrayWithCapacity:windowCount];
                for (id tr in windowTracks) {
                    [feats addObject:SGAutoMixFeaturesForTrack(tr)];
                }

                BOOL anySignal = NO;
                double *matrix = (double *)calloc(windowCount * windowCount, sizeof(double));
                double *anchorScores = (double *)calloc(windowCount, sizeof(double));
                if (!matrix || !anchorScores) {
                    free(matrix);
                    free(anchorScores);
                    res.status = SGAutoMixPreflightUnavailable;
                    res.shortSummary = @"Memory error";
                    res.summary = @"Memory allocation failed";
                    dispatch_async(dispatch_get_main_queue(), ^{ completion(res); });
                    return;
                }

                for (NSUInteger i = 0; i < windowCount; i++) {
                    if (anchorFeat) anchorScores[i] = pairScore(anchorFeat, feats[i], &anySignal);
                    for (NSUInteger j = 0; j < windowCount; j++) {
                        if (i == j) continue;
                        matrix[i * windowCount + j] = pairScore(feats[i], feats[j], &anySignal);
                    }
                }

                NSUInteger *baseOrder = (NSUInteger *)calloc(windowCount, sizeof(NSUInteger));
                NSUInteger *optOrder = (NSUInteger *)calloc(windowCount, sizeof(NSUInteger));
                BOOL *used = (BOOL *)calloc(windowCount, sizeof(BOOL));
                if (!baseOrder || !optOrder || !used) {
                    free(matrix);
                    free(anchorScores);
                    free(baseOrder);
                    free(optOrder);
                    free(used);
                    res.status = SGAutoMixPreflightUnavailable;
                    res.shortSummary = @"Memory error";
                    res.summary = @"Memory allocation failed";
                    dispatch_async(dispatch_get_main_queue(), ^{ completion(res); });
                    return;
                }

                for (NSUInteger i = 0; i < windowCount; i++) baseOrder[i] = i;

                // Greedy nearest-neighbor with 1-step lookahead
                NSInteger prevIdx = -1;
                for (NSUInteger step = 0; step < windowCount; step++) {
                    NSInteger bestIdx = -1;
                    double bestScore = -1.0;
                    for (NSUInteger cand = 0; cand < windowCount; cand++) {
                        if (used[cand]) continue;
                        double s = (prevIdx < 0)
                            ? (anchorFeat ? anchorScores[cand] : 0.30)
                            : matrix[(NSUInteger)prevIdx * windowCount + cand];

                        double lookahead = 0.0;
                        for (NSUInteger next = 0; next < windowCount; next++) {
                            if (used[next] || next == cand) continue;
                            double ns = matrix[cand * windowCount + next];
                            if (ns > lookahead) lookahead = ns;
                        }
                        double combined = s + 0.25 * lookahead;
                        if (combined > bestScore) {
                            bestScore = combined;
                            bestIdx = (NSInteger)cand;
                        }
                    }
                    if (bestIdx < 0) break;
                    optOrder[step] = (NSUInteger)bestIdx;
                    used[bestIdx] = YES;
                    prevIdx = bestIdx;
                }

                // Bounded 2-opt local refinement
                NSUInteger swaps = 0;
                BOOL improved = YES;
                while (improved && swaps < 64) {
                    improved = NO;
                    double curTotal = 0;
                    ratioForOrder(anchorFeat, feats, optOrder, windowCount, &curTotal);
                    for (NSUInteger i = 0; i + 1 < windowCount && swaps < 64; i++) {
                        for (NSUInteger j = i + 1; j < windowCount && swaps < 64; j++) {
                            for (NSUInteger a = i, b = j; a < b; a++, b--) {
                                NSUInteger tmp = optOrder[a];
                                optOrder[a] = optOrder[b];
                                optOrder[b] = tmp;
                            }
                            double newTotal = 0;
                            ratioForOrder(anchorFeat, feats, optOrder, windowCount, &newTotal);
                            if (newTotal > curTotal + 1e-6) {
                                curTotal = newTotal;
                                improved = YES;
                                swaps++;
                            } else {
                                for (NSUInteger a = i, b = j; a < b; a++, b--) {
                                    NSUInteger tmp = optOrder[a];
                                    optOrder[a] = optOrder[b];
                                    optOrder[b] = tmp;
                                }
                            }
                        }
                    }
                }

                BOOL changed = NO;
                for (NSUInteger i = 0; i < windowCount; i++) {
                    if (optOrder[i] != i) {
                        changed = YES;
                        break;
                    }
                }

                double baseScore = 0, optScore = 0;
                double baseRatio = ratioForOrder(anchorFeat, feats, baseOrder, windowCount, &baseScore);
                double optRatio = ratioForOrder(anchorFeat, feats, optOrder, windowCount, &optScore);

                res.hasAcousticSignals = anySignal;
                res.orderChanged = changed;
                res.resolvedBPMCount = totalResolved;
                res.baselineMixableRatio = baseRatio;
                res.optimizedMixableRatio = optRatio;
                res.sourceBreakdown = [NSString stringWithFormat:@"%lu ReccoBeats · %lu Deezer · %lu cached",
                                       (unsigned long)reccoCount, (unsigned long)deezerCount, (unsigned long)cacheCount];

                if (anySignal && optRatio < 0.35) {
                    res.status = SGAutoMixPreflightLowMixability;
                    res.shortSummary = [NSString stringWithFormat:@"Low mix (%.0f%%)", optRatio * 100.0];
                    res.summary = [NSString stringWithFormat:@"Low mixability (%.0f%% compatible pairs)", optRatio * 100.0];
                    res.userMessage = [NSString stringWithFormat:
                        @"Only %.0f%% of upcoming track pairs in this queue meet AutoMix beat-matching compatibility. "
                         "Switch to Crossfade for smoother blends, or keep playing.",
                        optRatio * 100.0];
                } else {
                    NSMutableArray *finalQueue = [NSMutableArray arrayWithCapacity:snapshot.count];
                    [finalQueue addObjectsFromArray:handQueued];
                    for (NSUInteger i = 0; i < windowCount; i++) {
                        [finalQueue addObject:windowTracks[optOrder[i]]];
                    }
                    [finalQueue addObjectsFromArray:tailTracks];
                    [finalQueue addObjectsFromArray:untouched];

                    res.status = SGAutoMixPreflightReady;
                    res.reorderedTracks = finalQueue;
                    res.shortSummary = anySignal
                        ? [NSString stringWithFormat:@"%lu tracks · %.0f%% mix", (unsigned long)windowCount, optRatio * 100.0]
                        : [NSString stringWithFormat:@"%lu tracks · no BPM", (unsigned long)windowCount];
                    res.summary = anySignal
                        ? [NSString stringWithFormat:@"%lu tracks (%lu/%lu BPMs · %.0f%% → %.0f%% mixable)",
                           (unsigned long)windowCount, (unsigned long)totalResolved, (unsigned long)tracksToFetch.count,
                           baseRatio * 100.0, optRatio * 100.0]
                        : [NSString stringWithFormat:@"%lu tracks (no BPM metadata available)",
                           (unsigned long)windowCount];
                }

                free(matrix);
                free(anchorScores);
                free(baseOrder);
                free(optOrder);
                free(used);

                dispatch_async(dispatch_get_main_queue(), ^{ completion(res); });
            });
        });
    });
}
