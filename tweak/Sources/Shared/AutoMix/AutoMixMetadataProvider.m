#import "AutoMixMetadataProvider.h"
#import "AutoMix.h"
#import "Shared/Player/PlayerState.h"
#import <objc/message.h>
#include <math.h>

@implementation SGAutoMixTrackFeatures
@end

static NSCache<NSString *, SGAutoMixTrackFeatures *> *featureCache(void) {
    static NSCache<NSString *, SGAutoMixTrackFeatures *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 512;
    });
    return cache;
}

static id safeCall(id obj, NSString *name) {
    if (!obj) return nil;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static double parseDouble(NSDictionary *dict, NSArray<NSString *> *keys) {
    for (NSString *key in keys) {
        id val = dict[key];
        double num = NAN;
        if ([val isKindOfClass:NSNumber.class]) {
            num = [val doubleValue];
        } else if ([val isKindOfClass:NSString.class]) {
            NSScanner *scanner = [NSScanner scannerWithString:val];
            if (![scanner scanDouble:&num] || !scanner.isAtEnd) num = NAN;
        }
        if (isfinite(num)) return num;
    }
    return NAN;
}

static NSInteger parseKey(NSDictionary *dict) {
    double val = parseDouble(dict, @[@"audio.key", @"automix.key", @"key"]);
    if (!isfinite(val)) return -1;
    NSInteger k = (NSInteger)llround(val);
    return (k >= 0 && k < 12) ? k : -1;
}

SGAutoMixTrackFeatures *SGAutoMixFeaturesForTrack(id track) {
    if (!track) return nil;
    NSString *uri = SGURIString(safeCall(track, @"URI"));
    NSDictionary *meta = safeCall(track, @"metadata");
    if (![meta isKindOfClass:NSDictionary.class]) meta = @{};

    if (uri.length) {
        SGAutoMixTrackFeatures *cached = [featureCache() objectForKey:uri];
        if (cached && (cached.hasServerPlan || !SGAutoMixHasTransition(meta))) {
            return cached;
        }
    }

    SGAutoMixTrackFeatures *f = [SGAutoMixTrackFeatures new];
    f.uri = uri ?: @"";
    id title = safeCall(track, @"trackTitle");
    f.title = [title isKindOfClass:NSString.class] ? title : @"";
    f.artistURI = SGURIString(safeCall(track, @"artistURI")) ?: @"";
    id provider = safeCall(track, @"provider");
    f.provider = [provider isKindOfClass:NSString.class] ? provider : @"";

    f.hasServerPlan = SGAutoMixHasTransition(meta);
    id target = meta[@"automix.transition_uri"] ?: meta[@"automix.fade_out_transition_uri"];
    f.transitionTargetURI = [target isKindOfClass:NSString.class] ? target : nil;

    double genericBPM = parseDouble(meta, @[@"audio.tempo", @"tempo", @"bpm"]);
    double outBPM = parseDouble(meta, @[@"automix.fade_out_cuepoint.tempo"]);
    double inBPM = parseDouble(meta, @[@"automix.fade_in_cuepoint.tempo"]);
    f.fadeOutTempoBPM = isfinite(outBPM) && outBPM > 0 ? outBPM : genericBPM;
    f.fadeInTempoBPM = isfinite(inBPM) && inBPM > 0 ? inBPM : genericBPM;

    f.mixability = parseDouble(meta, @[@"md_mixability", @"automix.mixability"]);
    f.musicalKey = parseKey(meta);
    f.energy = parseDouble(meta, @[@"audio.energy", @"energy"]);

    if (uri.length) {
        [featureCache() setObject:f forKey:uri];
    }
    return f;
}

static double tempoRatioDelta(double bpmA, double bpmB) {
    if (!isfinite(bpmA) || !isfinite(bpmB) || bpmA <= 0 || bpmB <= 0) return NAN;
    double best = fabs(bpmA - bpmB) / MAX(bpmA, bpmB);
    double half = fabs(bpmA - bpmB * 0.5) / MAX(bpmA, bpmB * 0.5);
    double dbl = fabs(bpmA - bpmB * 2.0) / MAX(bpmA, bpmB * 2.0);
    return MIN(best, MIN(half, dbl));
}

double SGAutoMixPairCompatibilityScore(SGAutoMixTrackFeatures *from, SGAutoMixTrackFeatures *to, BOOL *outHasSignal) {
    if (!from || !to) {
        if (outHasSignal) *outHasSignal = NO;
        return 0.0;
    }

    if (from.transitionTargetURI.length && [from.transitionTargetURI isEqualToString:to.uri]) {
        if (outHasSignal) *outHasSignal = YES;
        return 1.0;
    }

    BOOL hasSignal = NO;
    double score = 0.0;

    double delta = tempoRatioDelta(from.fadeOutTempoBPM, to.fadeInTempoBPM);
    if (isfinite(delta)) {
        hasSignal = YES;
        if (delta <= 0.03) score += 0.55;
        else if (delta <= 0.06) score += 0.40;
        else if (delta <= 0.10) score += 0.20;
        else if (delta <= 0.15) score += 0.08;
    }

    if (isfinite(from.mixability) && isfinite(to.mixability)) {
        hasSignal = YES;
        double avg = (from.mixability + to.mixability) * 0.5;
        if (from.mixability < 0.35 || to.mixability < 0.35) avg *= 0.4;
        score += MAX(0.0, MIN(1.0, avg)) * 0.25;
    }

    if (from.musicalKey >= 0 && to.musicalKey >= 0) {
        hasSignal = YES;
        NSInteger diff = (to.musicalKey - from.musicalKey + 12) % 12;
        if (diff == 0 || diff == 5 || diff == 7) score += 0.15;
        else if (diff == 2 || diff == 10) score += 0.07;
    }

    if (isfinite(from.energy) && isfinite(to.energy)) {
        hasSignal = YES;
        double eDelta = fabs(from.energy - to.energy);
        if (eDelta <= 0.25) score += 0.10;
    }

    if (from.hasServerPlan && to.hasServerPlan) {
        hasSignal = YES;
        score += 0.25;
    }

    if (!hasSignal) {
        score = 0.30;
        if (from.artistURI.length && [from.artistURI isEqualToString:to.artistURI]) score += 0.10;
    }

    if (outHasSignal) *outHasSignal = hasSignal;
    return MAX(0.0, MIN(1.0, score));
}
