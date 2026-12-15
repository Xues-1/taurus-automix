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

@interface SGDeezerPump : NSObject
@property (nonatomic, strong) NSLock *lock;
@property (nonatomic, copy) NSArray<SGAutoMixTrackFeatures *> *items;
@property (nonatomic) NSUInteger nextIndex;
@property (nonatomic) NSUInteger active;
@property (nonatomic) NSUInteger hits;
@property (nonatomic) BOOL finished;
@property (nonatomic, copy) void (^onDone)(NSUInteger hits);
- (void)start;
@end

@implementation SGDeezerPump
- (void)finishIfNeeded {
    [self.lock lock];
    if (self.finished) {
        [self.lock unlock];
        return;
    }
    self.finished = YES;
    NSUInteger h = self.hits;
    void (^done)(NSUInteger) = self.onDone;
    self.onDone = nil;
    [self.lock unlock];
    if (done) done(h);
}

- (void)start {
    [self.lock lock];
    if (self.finished) {
        [self.lock unlock];
        return;
    }
    while (self.active < 4 && self.nextIndex < self.items.count) {
        SGAutoMixTrackFeatures *item = self.items[self.nextIndex++];
        self.active++;
        [self.lock unlock];
        extern void SGAutoMixAsyncFetchDeezerOne(SGAutoMixTrackFeatures *f, void (^completion)(BOOL hit));
        SGAutoMixAsyncFetchDeezerOne(item, ^(BOOL hit) {
            [self.lock lock];
            if (hit) self.hits++;
            if (self.active > 0) self.active--;
            BOOL doneNow = (self.nextIndex >= self.items.count && self.active == 0);
            [self.lock unlock];
            if (doneNow) [self finishIfNeeded];
            else [self start];
        });
        [self.lock lock];
    }
    BOOL emptyDone = (self.nextIndex >= self.items.count && self.active == 0);
    [self.lock unlock];
    if (emptyDone) [self finishIfNeeded];
}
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
        cfg.HTTPMaximumConnectionsPerHost = 6;
        session = [NSURLSession sessionWithConfiguration:cfg];
    });
    return session;
}

static id safeGet(id obj, NSString *name) {
    if (!obj) return nil;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static double parseDouble(id value) {
    if ([value isKindOfClass:NSNumber.class]) return [value doubleValue];
    if (![value isKindOfClass:NSString.class]) return NAN;
    double n = NAN;
    NSScanner *sc = [NSScanner scannerWithString:value];
    return ([sc scanDouble:&n] && sc.isAtEnd) ? n : NAN;
}

static NSString *camelotForKeyMode(NSInteger key, NSInteger mode) {
    if (key < 0 || key > 11 || (mode != 0 && mode != 1)) return nil;
    static NSString *majorMap[12] = { @"8B", @"3B", @"10B", @"5B", @"12B", @"7B", @"2B", @"9B", @"4B", @"11B", @"6B", @"1B" };
    static NSString *minorMap[12] = { @"5A", @"12A", @"7A", @"2A", @"9A", @"4A", @"11A", @"6A", @"1A", @"8A", @"3A", @"10A" };
    return mode == 1 ? majorMap[key] : minorMap[key];
}

static BOOL parseCamelot(NSString *code, NSInteger *outNum, char *outLetter) {
    if (![code isKindOfClass:NSString.class] || code.length < 2) return NO;
    unichar last = [code characterAtIndex:code.length - 1];
    if (last != 'A' && last != 'B' && last != 'a' && last != 'b') return NO;
    NSInteger num = [[code substringToIndex:code.length - 1] integerValue];
    if (num < 1 || num > 12) return NO;
    if (outNum) *outNum = num;
    if (outLetter) *outLetter = (char)toupper(last);
    return YES;
}

static NSString *spotifyTrackIDFromURI(NSString *uri) {
    if (![uri hasPrefix:@"spotify:track:"]) return nil;
    NSString *rest = [uri substringFromIndex:14];
    NSRange q = [rest rangeOfString:@"?"];
    if (q.location != NSNotFound) rest = [rest substringToIndex:q.location];
    return rest.length >= 16 ? rest : nil;
}

static double firstValidDouble(NSDictionary *meta, NSArray<NSString *> *keys) {
    for (NSString *k in keys) {
        double v = parseDouble(meta[k]);
        if (isfinite(v) && v > 0) return v;
    }
    return NAN;
}

static void saveFeaturesToMemoryAndDisk(SGAutoMixTrackFeatures *f) {
    if (!f || !f.uri.length || !isfinite(f.fadeOutTempoBPM) || f.fadeOutTempoBPM <= 0) return;
    [featureCache() setObject:f forKey:f.uri];
    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
    entry[@"bpm"] = @(f.fadeOutTempoBPM);
    if (f.musicalKey >= 0) entry[@"key"] = @(f.musicalKey);
    if (f.musicalMode == 0 || f.musicalMode == 1) entry[@"mode"] = @(f.musicalMode);
    if (f.camelotCode.length) entry[@"camelot"] = f.camelotCode;
    if (isfinite(f.energy)) entry[@"energy"] = @(f.energy);
    if (isfinite(f.danceability)) entry[@"dance"] = @(f.danceability);
    if (f.source.length) entry[@"src"] = f.source;
    writeDiskMirrorEntry(f.uri, entry);
}

static void hydrateFromDiskEntry(SGAutoMixTrackFeatures *f, NSDictionary *entry) {
    if (![entry isKindOfClass:NSDictionary.class]) return;
    double bpm = parseDouble(entry[@"bpm"]);
    if (!isfinite(bpm) || bpm <= 0) return;
    f.fadeOutTempoBPM = bpm;
    f.fadeInTempoBPM = bpm;
    f.musicalKey = entry[@"key"] ? [entry[@"key"] integerValue] : -1;
    f.musicalMode = entry[@"mode"] ? [entry[@"mode"] integerValue] : -1;
    f.camelotCode = [entry[@"camelot"] isKindOfClass:NSString.class] ? entry[@"camelot"]
        : camelotForKeyMode(f.musicalKey, f.musicalMode);
    f.energy = entry[@"energy"] ? parseDouble(entry[@"energy"]) : NAN;
    f.danceability = entry[@"dance"] ? parseDouble(entry[@"dance"]) : NAN;
    f.source = [entry[@"src"] isKindOfClass:NSString.class] ? entry[@"src"] : @"cache";
}

SGAutoMixTrackFeatures *SGAutoMixFeaturesForTrack(id track) {
    if (!track) return nil;
    NSString *uri = SGURIString(safeGet(track, @"URI"));
    if (!uri.length) return nil;

    id metaObj = safeGet(track, @"metadata");
    NSDictionary *meta = [metaObj isKindOfClass:NSDictionary.class] ? metaObj : @{};

    SGAutoMixTrackFeatures *cached = [featureCache() objectForKey:uri];
    if (cached && (cached.hasServerPlan || !SGAutoMixHasTransition(meta))) {
        return cached;
    }

    SGAutoMixTrackFeatures *f = [SGAutoMixTrackFeatures new];
    f.uri = uri;
    id tTitle = safeGet(track, @"trackTitle");
    f.title = [tTitle isKindOfClass:NSString.class] ? tTitle : ([meta[@"title"] isKindOfClass:NSString.class] ? meta[@"title"] : nil);
    id aName = safeGet(track, @"artistName");
    f.artistName = [aName isKindOfClass:NSString.class] ? aName : ([meta[@"artist_name"] isKindOfClass:NSString.class] ? meta[@"artist_name"] : nil);
    f.artistURI = SGURIString(safeGet(track, @"artistURI")) ?: ([meta[@"artist_uri"] isKindOfClass:NSString.class] ? meta[@"artist_uri"] : nil);
    id prov = safeGet(track, @"provider");
    f.provider = [prov isKindOfClass:NSString.class] ? prov : nil;

    f.hasServerPlan = SGAutoMixHasTransition(meta);
    id trans = meta[@"automix.transition_uri"];
    f.transitionTargetURI = [trans isKindOfClass:NSString.class] ? trans : nil;

    f.fadeOutTempoBPM = firstValidDouble(meta, @[@"automix.fade_out_cuepoint.tempo", @"audio.tempo", @"tempo", @"bpm"]);
    f.fadeInTempoBPM = firstValidDouble(meta, @[@"automix.fade_in_cuepoint.tempo", @"audio.tempo", @"tempo", @"bpm"]);
    if (!isfinite(f.fadeInTempoBPM) && isfinite(f.fadeOutTempoBPM)) f.fadeInTempoBPM = f.fadeOutTempoBPM;
    if (!isfinite(f.fadeOutTempoBPM) && isfinite(f.fadeInTempoBPM)) f.fadeOutTempoBPM = f.fadeInTempoBPM;

    f.fadeOutPositionSec = firstValidDouble(meta, @[@"automix.fade_out_cuepoint.position", @"audio.fade_out_start_time"]);
    f.fadeInPositionSec = firstValidDouble(meta, @[@"automix.fade_in_cuepoint.position", @"audio.fade_in_start_time"]);
    if (isfinite(f.fadeOutPositionSec) && f.fadeOutPositionSec > 1000.0) f.fadeOutPositionSec /= 1000.0;
    if (isfinite(f.fadeInPositionSec) && f.fadeInPositionSec > 1000.0) f.fadeInPositionSec /= 1000.0;

    f.mixability = parseDouble(meta[@"automix.mixability"]);
    f.energy = parseDouble(meta[@"audio.energy"]);
    f.danceability = parseDouble(meta[@"audio.danceability"]);
    f.speechiness = parseDouble(meta[@"audio.speechiness"]);

    double keyD = parseDouble(meta[@"audio.key"]);
    double modeD = parseDouble(meta[@"audio.mode"]);
    f.musicalKey = isfinite(keyD) ? (NSInteger)llround(keyD) : -1;
    f.musicalMode = isfinite(modeD) ? (NSInteger)llround(modeD) : -1;
    f.camelotCode = [meta[@"audio.camelot"] isKindOfClass:NSString.class] ? meta[@"audio.camelot"]
        : camelotForKeyMode(f.musicalKey, f.musicalMode);

    if (isfinite(f.fadeOutTempoBPM) && f.fadeOutTempoBPM > 0) {
        f.source = @"spotify";
        [featureCache() setObject:f forKey:uri];
    } else {
        NSDictionary *diskEntry = readDiskMirrorEntry(uri);
        if (diskEntry) {
            hydrateFromDiskEntry(f, diskEntry);
            [featureCache() setObject:f forKey:uri];
        }
    }
    return f;
}

static void asyncGETJSON(NSURL *url, NSTimeInterval timeout, void (^completion)(id json)) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url
                                                       cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                   timeoutInterval:timeout];
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [[apiSession() dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err || !data.length) {
            if (completion) completion(nil);
            return;
        }
        NSHTTPURLResponse *http = [resp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)resp : nil;
        if (http && (http.statusCode < 200 || http.statusCode >= 300)) {
            if (completion) completion(nil);
            return;
        }
        id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (completion) completion(json);
    }] resume];
}

static void applyReccoEntry(SGAutoMixTrackFeatures *f, NSDictionary *entry) {
    if (!f || ![entry isKindOfClass:NSDictionary.class]) return;
    double tempo = parseDouble(entry[@"tempo"]);
    if (!isfinite(tempo) || tempo <= 0) return;
    f.fadeOutTempoBPM = tempo;
    f.fadeInTempoBPM = tempo;
    double keyD = parseDouble(entry[@"key"]);
    double modeD = parseDouble(entry[@"mode"]);
    if (isfinite(keyD)) f.musicalKey = (NSInteger)llround(keyD);
    if (isfinite(modeD)) f.musicalMode = (NSInteger)llround(modeD);
    f.camelotCode = camelotForKeyMode(f.musicalKey, f.musicalMode);
    double e = parseDouble(entry[@"energy"]);
    if (isfinite(e)) f.energy = e;
    double d = parseDouble(entry[@"danceability"]);
    if (isfinite(d)) f.danceability = d;
    f.source = @"reccobeats";
    saveFeaturesToMemoryAndDisk(f);
}

static void asyncFetchReccoBeatsBatch(NSArray<SGAutoMixTrackFeatures *> *batch,
                                      void (^completion)(NSUInteger hits)) {
    if (!batch.count) {
        if (completion) completion(0);
        return;
    }
    NSMutableDictionary<NSString *, SGAutoMixTrackFeatures *> *byID = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *ids = [NSMutableArray array];
    for (SGAutoMixTrackFeatures *f in batch) {
        NSString *tid = spotifyTrackIDFromURI(f.uri);
        if (tid.length && !byID[tid]) {
            byID[tid] = f;
            [ids addObject:tid];
        }
    }
    if (!ids.count) {
        if (completion) completion(0);
        return;
    }

    NSString *urlStr = [NSString stringWithFormat:@"https://api.reccobeats.com/v1/audio-features?ids=%@",
                        [ids componentsJoinedByString:@","]];
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        if (completion) completion(0);
        return;
    }

    asyncGETJSON(url, 3.0, ^(id json) {
        NSArray *content = [json isKindOfClass:NSDictionary.class] ? json[@"content"] : ([json isKindOfClass:NSArray.class] ? json : nil);
        NSUInteger hits = 0;
        if ([content isKindOfClass:NSArray.class]) {
            for (id item in content) {
                if (![item isKindOfClass:NSDictionary.class]) continue;
                NSString *href = [item[@"href"] isKindOfClass:NSString.class] ? item[@"href"] : nil;
                NSString *tid = nil;
                if (href.length) {
                    NSRange r = [href rangeOfString:@"/track/"];
                    if (r.location != NSNotFound) {
                        tid = [href substringFromIndex:r.location + 7];
                        NSRange q = [tid rangeOfString:@"?"];
                        if (q.location != NSNotFound) tid = [tid substringToIndex:q.location];
                    }
                }
                if (!tid.length && [item[@"id"] isKindOfClass:NSString.class]) {
                    tid = item[@"id"];
                }
                SGAutoMixTrackFeatures *target = tid ? byID[tid] : nil;
                if (target) {
                    applyReccoEntry(target, item);
                    if (isfinite(target.fadeOutTempoBPM) && target.fadeOutTempoBPM > 0) hits++;
                }
            }
        }
        if (completion) completion(hits);
    });
}

void SGAutoMixAsyncFetchDeezerOne(SGAutoMixTrackFeatures *f, void (^completion)(BOOL hit)) {
    if (!f || !f.title.length) {
        if (completion) completion(NO);
        return;
    }
    NSString *rawQ = f.artistName.length
        ? [NSString stringWithFormat:@"artist:\"%@\" track:\"%@\"", f.artistName, f.title]
        : [NSString stringWithFormat:@"\"%@\"", f.title];
    NSString *encoded = [rawQ stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet];
    NSURL *searchURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.deezer.com/search?q=%@&limit=1", encoded ?: @""]];
    if (!searchURL) {
        if (completion) completion(NO);
        return;
    }

    asyncGETJSON(searchURL, 2.5, ^(id searchJSON) {
        NSArray *data = [searchJSON isKindOfClass:NSDictionary.class] ? searchJSON[@"data"] : nil;
        NSDictionary *first = ([data isKindOfClass:NSArray.class] && data.count) ? data.firstObject : nil;
        NSNumber *dzID = [first isKindOfClass:NSDictionary.class] ? first[@"id"] : nil;
        if (![dzID isKindOfClass:NSNumber.class]) {
            if (completion) completion(NO);
            return;
        }
        NSURL *trackURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://api.deezer.com/track/%@", dzID]];
        asyncGETJSON(trackURL, 2.5, ^(id trJSON) {
            if ([trJSON isKindOfClass:NSDictionary.class]) {
                double bpm = parseDouble(trJSON[@"bpm"]);
                if (isfinite(bpm) && bpm > 0) {
                    f.fadeOutTempoBPM = bpm;
                    f.fadeInTempoBPM = bpm;
                    f.source = @"deezer";
                    saveFeaturesToMemoryAndDisk(f);
                    if (completion) completion(YES);
                    return;
                }
            }
            if (completion) completion(NO);
        });
    });
}

void SGAutoMixPrefetchFeaturesForTracks(NSArray *tracks,
                                        void (^completion)(NSUInteger totalResolved, NSUInteger reccoCount,
                                                           NSUInteger deezerCount, NSUInteger cacheCount)) {
    if (!tracks.count) {
        if (completion) completion(0, 0, 0, 0);
        return;
    }
    ensureDiskMirrorLoadedAsync();

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSMutableArray<SGAutoMixTrackFeatures *> *all = [NSMutableArray arrayWithCapacity:tracks.count];
        NSMutableArray<SGAutoMixTrackFeatures *> *misses = [NSMutableArray array];
        __block NSUInteger cacheHits = 0;

        for (id tr in tracks) {
            SGAutoMixTrackFeatures *f = SGAutoMixFeaturesForTrack(tr);
            if (!f) continue;
            [all addObject:f];
            if (isfinite(f.fadeOutTempoBPM) && f.fadeOutTempoBPM > 0) cacheHits++;
            else [misses addObject:f];
        }

        if (!misses.count) {
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(cacheHits, 0, 0, cacheHits);
            });
            return;
        }

        __block BOOL finished = NO;
        __block NSUInteger reccoHits = 0;
        __block NSUInteger deezerHits = 0;
        NSLock *stateLock = [NSLock new];

        void (^finishOnce)(void) = ^{
            [stateLock lock];
            if (finished) {
                [stateLock unlock];
                return;
            }
            finished = YES;
            NSUInteger r = reccoHits, d = deezerHits, c = cacheHits;
            [stateLock unlock];
            if (r > 0 || d > 0) persistDiskCacheAsync();
            dispatch_async(dispatch_get_main_queue(), ^{
                if (completion) completion(c + r + d, r, d, c);
            });
        };

        // Hard 6.0s overall async deadline (no semaphore blocking!)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            finishOnce();
        });

        NSUInteger batchEnd = MIN((NSUInteger)40, misses.count);
        NSArray<SGAutoMixTrackFeatures *> *reccoBatch = [misses subarrayWithRange:NSMakeRange(0, batchEnd)];
        asyncFetchReccoBeatsBatch(reccoBatch, ^(NSUInteger hits) {
            [stateLock lock];
            reccoHits = hits;
            BOOL alreadyDone = finished;
            [stateLock unlock];
            if (alreadyDone) return;

            NSMutableArray<SGAutoMixTrackFeatures *> *stillMissing = [NSMutableArray array];
            for (SGAutoMixTrackFeatures *f in misses) {
                if (!isfinite(f.fadeOutTempoBPM) || f.fadeOutTempoBPM <= 0) {
                    [stillMissing addObject:f];
                }
                if (stillMissing.count >= 15) break; // capped to next 15 misses
            }
            if (!stillMissing.count) {
                finishOnce();
                return;
            }

            // Rate-capped to at most 4 concurrent async Deezer lookups without retain cycles
            SGDeezerPump *pump = [SGDeezerPump new];
            pump.lock = stateLock;
            pump.items = stillMissing;
            pump.onDone = ^(NSUInteger dHits) {
                [stateLock lock];
                deezerHits = dHits;
                [stateLock unlock];
                finishOnce();
            };
            [pump start];
        });
    });
}

NSString *SGAutoMixTrackFeatureLine(id track) {
    if (!track) return nil;
    SGAutoMixTrackFeatures *f = SGAutoMixFeaturesForTrack(track);
    if (!f || !isfinite(f.fadeOutTempoBPM) || f.fadeOutTempoBPM <= 0) return nil;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    [parts addObject:[NSString stringWithFormat:@"%.0f BPM", f.fadeOutTempoBPM]];
    if (f.camelotCode.length) [parts addObject:f.camelotCode];
    if (isfinite(f.energy)) [parts addObject:[NSString stringWithFormat:@"E %.2f", f.energy]];
    return [parts componentsJoinedByString:@" · "];
}

double SGAutoMixEffectiveTempoDelta(double bpmA, double bpmB,
                                    double *outFoldMultiplier,
                                    double *outStretchDelta) {
    if (!isfinite(bpmA) || !isfinite(bpmB) || bpmA <= 0 || bpmB <= 0) {
        if (outFoldMultiplier) *outFoldMultiplier = 1.0;
        if (outStretchDelta) *outStretchDelta = NAN;
        return NAN;
    }
    static const double kFactors[3] = { 0.5, 1.0, 2.0 };
    double bestFactor = 1.0;
    double bestDelta = INFINITY;
    BOOL foundInRange = NO;

    for (int i = 0; i < 3; i++) {
        double foldedB = bpmB * kFactors[i];
        if (foldedB < 55.0 || foldedB > 190.0) continue;
        double denom = fmax(bpmA, foldedB);
        double delta = denom > 0 ? fabs(bpmA - foldedB) / denom : INFINITY;
        if (!foundInRange || delta < bestDelta) {
            foundInRange = YES;
            bestDelta = delta;
            bestFactor = kFactors[i];
        }
    }
    double foldedB = bpmB * bestFactor;
    double denom = fmax(bpmA, foldedB);
    double delta = denom > 0 ? fabs(bpmA - foldedB) / denom : NAN;
    if (outFoldMultiplier) *outFoldMultiplier = bestFactor;
    if (outStretchDelta) *outStretchDelta = (foldedB > 0) ? fabs((bpmA / foldedB) - 1.0) : NAN;
    return delta;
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

    double delta = SGAutoMixEffectiveTempoDelta(from.fadeOutTempoBPM, to.fadeInTempoBPM, NULL, NULL);
    if (isfinite(delta)) {
        hasSignal = YES;
        if (delta <= 0.03) score += 0.50;
        else if (delta <= 0.05) score += 0.42;
        else if (delta <= 0.08) score += 0.25;
        else if (delta <= 0.14) score += 0.08;
    }

    char letA = 0, letB = 0;
    NSInteger cDist = camelotDistance(from.camelotCode, to.camelotCode, &letA, &letB);
    if (cDist >= 0) {
        hasSignal = YES;
        if (cDist == 0 && letA == letB) score += 0.22;
        else if ((cDist == 1 && letA == letB) || (cDist == 0 && letA != letB)) score += 0.16;
        else if (cDist == 2 && letA == letB) score += 0.08;
    }

    if (isfinite(from.energy) && isfinite(to.energy)) {
        hasSignal = YES;
        if (fabs(from.energy - to.energy) <= 0.25) score += 0.12;
    }

    if (from.hasServerPlan && to.hasServerPlan) {
        hasSignal = YES;
        score += 0.20;
    }

    if (!hasSignal) {
        score = 0.30;
        if (from.artistURI.length && [from.artistURI isEqualToString:to.artistURI]) score += 0.10;
    }

    if (outHasSignal) *outHasSignal = hasSignal;
    return MAX(0.0, MIN(1.0, score));
}

NSInteger SGAutoMixAdaptiveBlendSeconds(id currentTrack, id nextTrack, NSInteger maxSeconds,
                                        NSString **outReason, BOOL *outIsClash) {
    NSInteger cap = MAX(1, MIN(12, maxSeconds));
    if (outIsClash) *outIsClash = NO;

    SGAutoMixTrackFeatures *a = currentTrack ? SGAutoMixFeaturesForTrack(currentTrack) : nil;
    SGAutoMixTrackFeatures *b = nextTrack ? SGAutoMixFeaturesForTrack(nextTrack) : nil;
    if (!a || !b || !isfinite(a.fadeOutTempoBPM) || !isfinite(b.fadeInTempoBPM) || a.fadeOutTempoBPM <= 0 || b.fadeInTempoBPM <= 0) {
        if (outReason) *outReason = @"configured crossfade";
        return cap;
    }

    double delta = SGAutoMixEffectiveTempoDelta(a.fadeOutTempoBPM, b.fadeInTempoBPM, NULL, NULL);
    char letA = 0, letB = 0;
    NSInteger cDist = camelotDistance(a.camelotCode, b.camelotCode, &letA, &letB);
    BOOL harmonic = (cDist == 0) || (cDist == 1 && letA == letB);
    BOOL dissonantKey = (cDist >= 4);
    double barSec = (60.0 / a.fadeOutTempoBPM) * 4.0;

    if (delta <= 0.05 && !dissonantKey) {
        NSInteger targetBars = harmonic ? 3 : 2;
        NSInteger secs = (NSInteger)llround(barSec * targetBars);
        if (secs > 10) secs = (NSInteger)llround(barSec * 2.0);
        if (secs > 10) secs = (NSInteger)llround(barSec);
        secs = MAX(3, MIN(MIN(10, cap), secs));
        if (outReason) {
            *outReason = harmonic ? @"bar-aligned · harmonic match" : @"bar-aligned · tempo match";
        }
        return secs;
    }
    if (delta <= 0.08 && !dissonantKey) {
        NSInteger secs = MAX(3, MIN(MIN(8, cap), (NSInteger)llround(barSec * 2.0)));
        if (outReason) *outReason = @"bar-aligned · close tempo";
        return secs;
    }

    if (outIsClash) *outIsClash = YES;
    if (outReason) *outReason = dissonantKey ? @"echo-out · key clash" : @"echo-out · tempo clash";
    return 1;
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
    double fold = 1.0;
    double delta = SGAutoMixEffectiveTempoDelta(a.fadeOutTempoBPM, b.fadeInTempoBPM, &fold, NULL);
    if (isfinite(delta)) {
        if (fabs(fold - 1.0) > 0.01) {
            NSString *foldTag = (fold > 1.0) ? @"2× fold" : @"0.5× fold";
            [lines addObject:[NSString stringWithFormat:@"Tempo delta: %.1f%% (%@: %.0f → %.0f BPM)",
                              delta * 100.0, foldTag, a.fadeOutTempoBPM, b.fadeInTempoBPM]];
        } else {
            [lines addObject:[NSString stringWithFormat:@"Tempo delta: %.1f%% (%.0f → %.0f BPM)",
                              delta * 100.0, a.fadeOutTempoBPM, b.fadeInTempoBPM]];
        }
    }
    char letA = 0, letB = 0;
    NSInteger cDist = camelotDistance(a.camelotCode, b.camelotCode, &letA, &letB);
    if (cDist >= 0) {
        NSString *rel = (cDist == 0 && letA == letB) ? @"exact key"
            : ((cDist <= 1 && letA == letB) || (cDist == 0 && letA != letB)) ? @"harmonic"
            : @"key shift";
        [lines addObject:[NSString stringWithFormat:@"Camelot: %@ → %@ (%@)", a.camelotCode, b.camelotCode, rel]];
    }
    return lines.count ? [lines componentsJoinedByString:@"\n"] : nil;
}
