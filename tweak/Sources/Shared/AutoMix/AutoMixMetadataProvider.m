#import "AutoMixMetadataProvider.h"
#import "AutoMix.h"
#import "Core/SGLog.h"
#import "Shared/Player/PlayerState.h"
#import <objc/message.h>
#import <os/lock.h>
#include <math.h>
#include <stdlib.h>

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

static dispatch_queue_t cacheIOQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        q = dispatch_queue_create("com.spotifyglass.automix.cache", DISPATCH_QUEUE_SERIAL);
    });
    return q;
}

static NSURL *diskCacheURL(void) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *dir = [caches URLByAppendingPathComponent:@"spoti.pw/AutoMix" isDirectory:YES];
    return [dir URLByAppendingPathComponent:@"features-cache.json"];
}

static os_unfair_lock sg_diskLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSDictionary *> *sg_diskMirror;
static BOOL sg_diskLoaded = NO;
static BOOL sg_diskReady = NO;

static void ensureDiskMirrorLoadedAsync(void) {
    os_unfair_lock_lock(&sg_diskLock);
    BOOL started = sg_diskLoaded;
    if (!started) {
        sg_diskLoaded = YES;
        if (!sg_diskMirror) sg_diskMirror = [NSMutableDictionary dictionary];
    }
    os_unfair_lock_unlock(&sg_diskLock);
    if (started) return;

    dispatch_async(cacheIOQueue(), ^{
        NSData *data = [NSData dataWithContentsOfURL:diskCacheURL()];
        id obj = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        os_unfair_lock_lock(&sg_diskLock);
        if ([obj isKindOfClass:NSDictionary.class]) {
            [sg_diskMirror addEntriesFromDictionary:obj];
        }
        sg_diskReady = YES;
        os_unfair_lock_unlock(&sg_diskLock);
    });
}

static BOOL isDiskMirrorReady(void) {
    os_unfair_lock_lock(&sg_diskLock);
    BOOL ready = sg_diskReady;
    os_unfair_lock_unlock(&sg_diskLock);
    return ready;
}

static NSDictionary *readDiskMirrorEntry(NSString *uri) {
    if (!uri.length) return nil;
    ensureDiskMirrorLoadedAsync();
    os_unfair_lock_lock(&sg_diskLock);
    NSDictionary *entry = sg_diskMirror[uri];
    os_unfair_lock_unlock(&sg_diskLock);
    return entry;
}

static void writeDiskMirrorEntry(NSString *uri, NSDictionary *entry) {
    if (!uri.length || !entry) return;
    ensureDiskMirrorLoadedAsync();
    os_unfair_lock_lock(&sg_diskLock);
    sg_diskMirror[uri] = entry;
    os_unfair_lock_unlock(&sg_diskLock);
}

static void persistDiskCacheAsync(void) {
    dispatch_async(cacheIOQueue(), ^{
        os_unfair_lock_lock(&sg_diskLock);
        if (sg_diskMirror.count > 2000) {
            NSArray *keys = sg_diskMirror.allKeys;
            NSUInteger toRemove = sg_diskMirror.count - 1800;
            for (NSUInteger i = 0; i < toRemove; i++) {
                [sg_diskMirror removeObjectForKey:keys[i]];
            }
        }
        NSDictionary *snapshot = [sg_diskMirror copy];
        os_unfair_lock_unlock(&sg_diskLock);
        if (!snapshot.count) return;
        NSURL *url = diskCacheURL();
        [NSFileManager.defaultManager createDirectoryAtURL:[url URLByDeletingLastPathComponent]
                               withIntermediateDirectories:YES
                                                attributes:nil
                                                     error:nil];
        NSData *json = [NSJSONSerialization dataWithJSONObject:snapshot options:0 error:nil];
        if (json.length) {
            [json writeToURL:url atomically:YES];
        }
    });
}

static NSURLSession *apiSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 3.0;
        cfg.timeoutIntervalForResource = 5.0;
        cfg.HTTPAdditionalHeaders = @{
            @"User-Agent": @"Taurus " @SG_VERSION,
            @"Accept": @"application/json"
        };
        session = [NSURLSession sessionWithConfiguration:cfg];
    });
    return session;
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

static NSInteger parseMode(NSDictionary *dict) {
    double val = parseDouble(dict, @[@"audio.mode", @"automix.mode_int", @"mode"]);
    if (!isfinite(val)) return -1;
    NSInteger m = (NSInteger)llround(val);
    return (m == 0 || m == 1) ? m : -1;
}

static NSString *camelotForKeyMode(NSInteger key, NSInteger mode) {
    if (key < 0 || key >= 12 || (mode != 0 && mode != 1)) return nil;
    static const NSInteger kMajorWheel[12] = {8, 3, 10, 5, 12, 7, 2, 9, 4, 11, 6, 1};
    static const NSInteger kMinorWheel[12] = {5, 12, 7, 2, 9, 4, 11, 6, 1, 8, 3, 10};
    NSInteger num = (mode == 1) ? kMajorWheel[key] : kMinorWheel[key];
    return [NSString stringWithFormat:@"%ld%s", (long)num, (mode == 1) ? "B" : "A"];
}

static BOOL parseCamelot(NSString *code, NSInteger *outNum, char *outLetter) {
    if (![code isKindOfClass:NSString.class] || code.length < 2) return NO;
    char letter = (char)[code characterAtIndex:code.length - 1];
    if (letter != 'A' && letter != 'B') return NO;
    NSInteger num = [[code substringToIndex:code.length - 1] integerValue];
    if (num < 1 || num > 12) return NO;
    if (outNum) *outNum = num;
    if (outLetter) *outLetter = letter;
    return YES;
}

static NSString *spotifyTrackIDFromURI(NSString *uri) {
    if (![uri isKindOfClass:NSString.class]) return nil;
    if (![uri hasPrefix:@"spotify:track:"]) return nil;
    NSString *tail = [uri substringFromIndex:14];
    NSRange q = [tail rangeOfString:@"?"];
    if (q.location != NSNotFound) tail = [tail substringToIndex:q.location];
    return tail.length >= 16 ? tail : nil;
}

static void applyDiskDictToFeatures(NSDictionary *d, SGAutoMixTrackFeatures *f) {
    if (![d isKindOfClass:NSDictionary.class] || !f) return;
    double bpm = [d[@"bpm"] isKindOfClass:NSNumber.class] ? [d[@"bpm"] doubleValue] : NAN;
    if (isfinite(bpm) && bpm > 0) {
        if (!isfinite(f.fadeOutTempoBPM) || f.fadeOutTempoBPM <= 0) f.fadeOutTempoBPM = bpm;
        if (!isfinite(f.fadeInTempoBPM) || f.fadeInTempoBPM <= 0) f.fadeInTempoBPM = bpm;
    }
    if (f.musicalKey < 0 && [d[@"key"] isKindOfClass:NSNumber.class]) {
        NSInteger k = [d[@"key"] integerValue];
        if (k >= 0 && k < 12) f.musicalKey = k;
    }
    if (f.musicalMode < 0 && [d[@"mode"] isKindOfClass:NSNumber.class]) {
        NSInteger m = [d[@"mode"] integerValue];
        if (m == 0 || m == 1) f.musicalMode = m;
    }
    if (!isfinite(f.energy) && [d[@"energy"] isKindOfClass:NSNumber.class]) {
        f.energy = [d[@"energy"] doubleValue];
    }
    if (!isfinite(f.danceability) && [d[@"danceability"] isKindOfClass:NSNumber.class]) {
        f.danceability = [d[@"danceability"] doubleValue];
    }
    if (!isfinite(f.speechiness) && [d[@"speechiness"] isKindOfClass:NSNumber.class]) {
        f.speechiness = [d[@"speechiness"] doubleValue];
    }
    if (!isfinite(f.mixability) && [d[@"mixability"] isKindOfClass:NSNumber.class]) {
        f.mixability = [d[@"mixability"] doubleValue];
    }
    if (!f.camelotCode.length) {
        f.camelotCode = camelotForKeyMode(f.musicalKey, f.musicalMode);
    }
    if (!f.source.length && [d[@"source"] isKindOfClass:NSString.class]) {
        f.source = d[@"source"];
    }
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
    id artistName = safeCall(track, @"artistName");
    f.artistName = [artistName isKindOfClass:NSString.class] ? artistName : @"";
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
    f.musicalMode = parseMode(meta);
    f.energy = parseDouble(meta, @[@"audio.energy", @"energy"]);
    f.danceability = NAN;
    f.speechiness = NAN;
    f.camelotCode = camelotForKeyMode(f.musicalKey, f.musicalMode);
    if (isfinite(f.fadeOutTempoBPM) && f.fadeOutTempoBPM > 0) {
        f.source = @"native";
    }

    double outPos = parseDouble(meta, @[@"automix.fade_out_cuepoint.position", @"audio.fade_out_start_time"]);
    double inPos = parseDouble(meta, @[@"automix.fade_in_cuepoint.position", @"audio.fade_in_start_time"]);
    double outDur = parseDouble(meta, @[@"automix.fade_out.duration", @"audio.fade_out_duration", @"audio.fade_overlap"]);
    double inDur = parseDouble(meta, @[@"automix.fade_in.duration", @"audio.fade_in_duration"]);
    double stopPos = parseDouble(meta, @[@"media.stop_position"]);
    f.fadeOutPositionSec = (isfinite(outPos) && outPos > 3600.0) ? outPos / 1000.0 : outPos;
    f.fadeInPositionSec = (isfinite(inPos) && inPos > 3600.0) ? inPos / 1000.0 : inPos;
    f.fadeOutDurationSec = (isfinite(outDur) && outDur > 60.0) ? outDur / 1000.0 : outDur;
    f.fadeInDurationSec = (isfinite(inDur) && inDur > 60.0) ? inDur / 1000.0 : inDur;
    f.stopPositionSec = (isfinite(stopPos) && stopPos > 3600.0) ? stopPos / 1000.0 : stopPos;

    if (uri.length) {
        NSDictionary *diskEntry = readDiskMirrorEntry(uri);
        if (diskEntry) {
            applyDiskDictToFeatures(diskEntry, f);
            if (!f.source.length) f.source = @"cache";
        }
        if ((isfinite(f.fadeOutTempoBPM) && f.fadeOutTempoBPM > 0) || isDiskMirrorReady()) {
            [featureCache() setObject:f forKey:uri];
        }
    }
    return f;
}

static void storeResolvedFeatures(NSString *uri, double bpm, NSInteger key, NSInteger mode,
                                  double energy, double danceability, double speechiness,
                                  double mixability, NSString *source) {
    if (!uri.length || !isfinite(bpm) || bpm <= 0) return;

    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[@"bpm"] = @(bpm);
    if (key >= 0 && key < 12) entry[@"key"] = @(key);
    if (mode == 0 || mode == 1) entry[@"mode"] = @(mode);
    if (isfinite(energy)) entry[@"energy"] = @(energy);
    if (isfinite(danceability)) entry[@"danceability"] = @(danceability);
    if (isfinite(speechiness)) entry[@"speechiness"] = @(speechiness);
    if (isfinite(mixability)) entry[@"mixability"] = @(mixability);
    if (source.length) entry[@"source"] = source;

    writeDiskMirrorEntry(uri, entry);

    SGAutoMixTrackFeatures *existing = [featureCache() objectForKey:uri];
    if (existing) {
        applyDiskDictToFeatures(entry, existing);
        existing.source = source;
    }
}

static NSDictionary *syncGETJSON(NSURL *url) {
    if (!url) return nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSDictionary *result = nil;
    NSURLSessionDataTask *task = [apiSession() dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (!error && data.length) {
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 200;
            if (status >= 200 && status < 300) {
                id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
                if ([obj isKindOfClass:NSDictionary.class]) {
                    result = obj;
                }
            }
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)));
    return result;
}

void SGAutoMixPrefetchFeaturesForTracks(NSArray *tracks,
                                        void (^completion)(NSUInteger totalResolved, NSUInteger reccoCount,
                                                           NSUInteger deezerCount, NSUInteger cacheCount)) {
    NSArray *snapshot = [tracks isKindOfClass:NSArray.class] ? [tracks copy] : @[];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        ensureDiskMirrorLoadedAsync();
        dispatch_sync(cacheIOQueue(), ^{});
        NSMutableArray<SGAutoMixTrackFeatures *> *needFetch = [NSMutableArray array];
        NSMutableSet<NSString *> *seenURIs = [NSMutableSet set];
        NSUInteger cacheCount = 0;

        for (id tr in snapshot) {
            SGAutoMixTrackFeatures *f = SGAutoMixFeaturesForTrack(tr);
            if (!f.uri.length || [seenURIs containsObject:f.uri]) continue;
            [seenURIs addObject:f.uri];
            if (isfinite(f.fadeOutTempoBPM) && f.fadeOutTempoBPM > 0) {
                cacheCount++;
            } else {
                [needFetch addObject:f];
            }
        }

        __block NSUInteger reccoCount = 0;
        __block NSUInteger deezerCount = 0;
        NSMutableArray<SGAutoMixTrackFeatures *> *stillMissing = [NSMutableArray array];

        // Tier 1: ReccoBeats batch API (up to 40 Spotify IDs per request)
        NSMutableDictionary<NSString *, NSString *> *idToURI = [NSMutableDictionary dictionary];
        NSMutableArray<NSString *> *ids = [NSMutableArray array];
        for (SGAutoMixTrackFeatures *f in needFetch) {
            NSString *tid = spotifyTrackIDFromURI(f.uri);
            if (tid.length) {
                idToURI[tid] = f.uri;
                [ids addObject:tid];
            } else {
                [stillMissing addObject:f];
            }
        }

        CFAbsoluteTime deadline = CFAbsoluteTimeGetCurrent() + 6.0;
        NSMutableSet<NSString *> *resolvedURIs = [NSMutableSet set];
        for (NSUInteger offset = 0; offset < ids.count; offset += 40) {
            if (CFAbsoluteTimeGetCurrent() >= deadline) break;
            NSUInteger len = MIN((NSUInteger)40, ids.count - offset);
            NSArray<NSString *> *chunk = [ids subarrayWithRange:NSMakeRange(offset, len)];
            NSString *urlStr = [NSString stringWithFormat:@"https://api.reccobeats.com/v1/audio-features?ids=%@",
                                [chunk componentsJoinedByString:@","]];
            NSDictionary *json = syncGETJSON([NSURL URLWithString:urlStr]);
            NSArray *content = [json[@"content"] isKindOfClass:NSArray.class] ? json[@"content"] : nil;
            for (id item in content) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *href = [item[@"href"] isKindOfClass:NSString.class] ? item[@"href"] : nil;
                if (!href.length) continue;
                NSString *tid = href.lastPathComponent;
                NSString *uri = idToURI[tid];
                if (!uri.length) continue;

                double bpm = [item[@"tempo"] isKindOfClass:NSNumber.class] ? [item[@"tempo"] doubleValue] : NAN;
                if (!isfinite(bpm) || bpm <= 0) continue;

                NSInteger key = [item[@"key"] isKindOfClass:NSNumber.class] ? [item[@"key"] integerValue] : -1;
                NSInteger mode = [item[@"mode"] isKindOfClass:NSNumber.class] ? [item[@"mode"] integerValue] : -1;
                double energy = [item[@"energy"] isKindOfClass:NSNumber.class] ? [item[@"energy"] doubleValue] : NAN;
                double dance = [item[@"danceability"] isKindOfClass:NSNumber.class] ? [item[@"danceability"] doubleValue] : NAN;
                double speech = [item[@"speechiness"] isKindOfClass:NSNumber.class] ? [item[@"speechiness"] doubleValue] : NAN;

                double mix = 0.65;
                if (isfinite(speech) && speech > 0.66) {
                    mix = 0.20;
                } else if (isfinite(dance) && isfinite(energy)) {
                    mix = MAX(0.0, MIN(1.0, 0.45 + 0.35 * dance + 0.20 * energy));
                }
                storeResolvedFeatures(uri, bpm, key, mode, energy, dance, speech, mix, @"reccobeats");
                [resolvedURIs addObject:uri];
                reccoCount++;
            }
        }

        for (SGAutoMixTrackFeatures *f in needFetch) {
            if (![resolvedURIs containsObject:f.uri] && spotifyTrackIDFromURI(f.uri)) {
                [stillMissing addObject:f];
            }
        }

        // Tier 2: Deezer public API fallback for any misses (bounded to 10 tracks and deadline)
        NSUInteger deezerCap = MIN((NSUInteger)10, stillMissing.count);
        for (NSUInteger i = 0; i < deezerCap; i++) {
            if (CFAbsoluteTimeGetCurrent() >= deadline) break;
            SGAutoMixTrackFeatures *f = stillMissing[i];
            if (!f.title.length || !f.artistName.length) continue;

            NSString *rawQuery = [NSString stringWithFormat:@"artist:\"%@\" track:\"%@\"", f.artistName, f.title];
            NSString *encoded = [rawQuery stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
            if (!encoded.length) continue;

            NSString *searchStr = [NSString stringWithFormat:@"https://api.deezer.com/search?q=%@&limit=1", encoded];
            NSDictionary *searchJSON = syncGETJSON([NSURL URLWithString:searchStr]);
            NSArray *data = [searchJSON[@"data"] isKindOfClass:NSArray.class] ? searchJSON[@"data"] : nil;
            NSDictionary *first = [data.firstObject isKindOfClass:NSDictionary.class] ? data.firstObject : nil;
            NSNumber *dzID = [first[@"id"] isKindOfClass:NSNumber.class] ? first[@"id"] : nil;
            if (!dzID) continue;

            NSString *trackStr = [NSString stringWithFormat:@"https://api.deezer.com/track/%@", dzID];
            NSDictionary *trJSON = syncGETJSON([NSURL URLWithString:trackStr]);
            double bpm = [trJSON[@"bpm"] isKindOfClass:NSNumber.class] ? [trJSON[@"bpm"] doubleValue] : NAN;
            if (!isfinite(bpm) || bpm <= 0) continue;

            double gain = [trJSON[@"gain"] isKindOfClass:NSNumber.class] ? [trJSON[@"gain"] doubleValue] : NAN;
            double energyProxy = isfinite(gain) ? MAX(0.1, MIN(1.0, (gain + 18.0) / 18.0)) : NAN;
            storeResolvedFeatures(f.uri, bpm, -1, -1, energyProxy, NAN, NAN, 0.65, @"deezer");
            deezerCount++;
        }

        if (reccoCount > 0 || deezerCount > 0) {
            persistDiskCacheAsync();
        }

        NSUInteger total = cacheCount + reccoCount + deezerCount;
        SGLog(@"automix: features resolved=%lu (recco=%lu deezer=%lu cache=%lu)",
              (unsigned long)total, (unsigned long)reccoCount, (unsigned long)deezerCount, (unsigned long)cacheCount);

        if (completion) {
            completion(total, reccoCount, deezerCount, cacheCount);
        }
    });
}

NSString *SGAutoMixTrackFeatureLine(id track) {
    SGAutoMixTrackFeatures *f = SGAutoMixFeaturesForTrack(track);
    if (!f || !isfinite(f.fadeOutTempoBPM) || f.fadeOutTempoBPM <= 0) return nil;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    [parts addObject:[NSString stringWithFormat:@"%.0f BPM", f.fadeOutTempoBPM]];
    if (f.camelotCode.length) [parts addObject:f.camelotCode];
    if (isfinite(f.energy)) [parts addObject:[NSString stringWithFormat:@"E %.2f", f.energy]];
    return [parts componentsJoinedByString:@" · "];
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
        if (delta <= 0.03) score += 0.50;
        else if (delta <= 0.06) score += 0.38;
        else if (delta <= 0.10) score += 0.20;
        else if (delta <= 0.15) score += 0.08;
    }

    NSInteger numA = 0, numB = 0;
    char letA = 0, letB = 0;
    if (parseCamelot(from.camelotCode, &numA, &letA) && parseCamelot(to.camelotCode, &numB, &letB)) {
        hasSignal = YES;
        NSInteger dist = labs(numA - numB);
        dist = MIN(dist, 12 - dist);
        if (dist == 0 && letA == letB) score += 0.20;
        else if ((dist == 1 && letA == letB) || (dist == 0 && letA != letB)) score += 0.15;
        else if (dist == 2 && letA == letB) score += 0.06;
    } else if (from.musicalKey >= 0 && to.musicalKey >= 0) {
        hasSignal = YES;
        NSInteger diff = (to.musicalKey - from.musicalKey + 12) % 12;
        if (diff == 0 || diff == 5 || diff == 7) score += 0.15;
        else if (diff == 2 || diff == 10) score += 0.07;
    }

    if (isfinite(from.energy) && isfinite(to.energy)) {
        hasSignal = YES;
        if (fabs(from.energy - to.energy) <= 0.25) score += 0.10;
    }

    if (isfinite(from.mixability) && isfinite(to.mixability)) {
        hasSignal = YES;
        double avg = (from.mixability + to.mixability) * 0.5;
        if (from.mixability < 0.35 || to.mixability < 0.35) avg *= 0.35;
        score += MAX(0.0, MIN(1.0, avg)) * 0.15;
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

static NSInteger camelotDistance(NSString *codeA, NSString *codeB, char *outLetA, char *outLetB) {
    NSInteger numA = 0, numB = 0;
    char letA = 0, letB = 0;
    if (!parseCamelot(codeA, &numA, &letA) || !parseCamelot(codeB, &numB, &letB)) return -1;
    if (outLetA) *outLetA = letA;
    if (outLetB) *outLetB = letB;
    NSInteger dist = labs(numA - numB);
    return MIN(dist, 12 - dist);
}

NSInteger SGAutoMixAdaptiveBlendSeconds(id currentTrack, id nextTrack, NSInteger maxSeconds, NSString **outReason) {
    NSInteger cap = MAX(1, MIN(12, maxSeconds));
    SGAutoMixTrackFeatures *a = currentTrack ? SGAutoMixFeaturesForTrack(currentTrack) : nil;
    SGAutoMixTrackFeatures *b = nextTrack ? SGAutoMixFeaturesForTrack(nextTrack) : nil;
    if (!a || !b || !isfinite(a.fadeOutTempoBPM) || !isfinite(b.fadeInTempoBPM) || a.fadeOutTempoBPM <= 0 || b.fadeInTempoBPM <= 0) {
        if (outReason) *outReason = @"configured crossfade";
        return cap;
    }

    double delta = tempoRatioDelta(a.fadeOutTempoBPM, b.fadeInTempoBPM);
    char letA = 0, letB = 0;
    NSInteger cDist = camelotDistance(a.camelotCode, b.camelotCode, &letA, &letB);
    BOOL harmonic = (cDist == 0) || (cDist == 1 && letA == letB);
    double barSec = (60.0 / a.fadeOutTempoBPM) * 4.0; // 1 bar (4 beats)

    if (delta <= 0.04) {
        NSInteger targetBars = harmonic ? 4 : 2;
        NSInteger secs = (NSInteger)llround(barSec * targetBars);
        if (secs > cap && targetBars == 4) secs = (NSInteger)llround(barSec * 2.0);
        if (secs > cap) secs = (NSInteger)llround(barSec);
        secs = MAX(3, MIN(cap, secs));
        if (outReason) {
            *outReason = harmonic ? @"bar-aligned · harmonic match" : @"bar-aligned · tempo match";
        }
        return secs;
    }
    if (delta <= 0.08) {
        NSInteger secs = MAX(3, MIN(cap, (NSInteger)llround(barSec * 2.0)));
        if (outReason) *outReason = @"bar-aligned · close tempo";
        return secs;
    }
    NSInteger shortSecs = MIN(cap, 3);
    if (outReason) *outReason = @"short blend · tempo mismatch";
    return shortSecs;
}

NSString *SGAutoMixPairDiagnostics(id currentTrack, id nextTrack) {
    if (!currentTrack || !nextTrack) return nil;
    SGAutoMixTrackFeatures *a = SGAutoMixFeaturesForTrack(currentTrack);
    SGAutoMixTrackFeatures *b = SGAutoMixFeaturesForTrack(nextTrack);
    BOOL hasSignal = NO;
    double score = SGAutoMixPairCompatibilityScore(a, b, &hasSignal);

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    if (hasSignal) {
        [lines addObject:[NSString stringWithFormat:@"Pair score: %.0f%%", score * 100.0]];
    }
    double delta = tempoRatioDelta(a.fadeOutTempoBPM, b.fadeInTempoBPM);
    if (isfinite(delta)) {
        [lines addObject:[NSString stringWithFormat:@"Tempo delta: %.1f%% (%.0f → %.0f BPM)",
                          delta * 100.0, a.fadeOutTempoBPM, b.fadeInTempoBPM]];
    }
    char letA = 0, letB = 0;
    NSInteger cDist = camelotDistance(a.camelotCode, b.camelotCode, &letA, &letB);
    if (cDist >= 0) {
        NSString *rel = (cDist == 0 && letA == letB) ? @"exact key"
            : ((cDist <= 1 && letA == letB) || (cDist == 0 && letA != letB)) ? @"harmonic"
            : @"key shift";
        [lines addObject:[NSString stringWithFormat:@"Camelot: %@ → %@ (%@)", a.camelotCode, b.camelotCode, rel]];
    }
    if (isfinite(a.fadeOutPositionSec) || isfinite(b.fadeInPositionSec)) {
        [lines addObject:[NSString stringWithFormat:@"Cuepoints: out %.1fs · in %.1fs",
                          isfinite(a.fadeOutPositionSec) ? a.fadeOutPositionSec : 0.0,
                          isfinite(b.fadeInPositionSec) ? b.fadeInPositionSec : 0.0]];
    } else {
        [lines addObject:@"Cuepoints: whole-track (no Spotify intro/outro)"];
    }
    return lines.count ? [lines componentsJoinedByString:@"\n"] : nil;
}
