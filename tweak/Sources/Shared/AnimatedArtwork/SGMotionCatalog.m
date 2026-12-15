// Animated album covers, artist logos and songs by ISRC from Apple Music's catalog. The catalog takes the developer
// token Apple Music's web player carries, so the token is read out of the web player's script and
// kept until it is about to expire. Answers are kept for the launch, and an album's for a week on disk.
#import "Core/SGCore.h"
#import "Core/SGDataRoot.h"
#import "AnimatedArtwork.h"
#import "SGMotionTicket.h"
#import "SGMotionCatalog.h"
#import "SGAlbumCovers.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/SpotifyMetadata/SGSpotifyAlbumIdentity.h"
#import "Shared/SpotifyMetadata/SGSpotifyMetadata.h"
#import "Shared/Haptics/Haptics.h"

static NSString *const kTokenKey = @"spotifyglass.motion.token";
static NSString *const kBrowse = @"https://music.apple.com/us/browse";
static NSString *const kSafari = @"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15";
// A token this close to its expiry is read again rather than used.
static const NSTimeInterval kTokenMargin = 3600;

static NSString *deviceStorefront(void) {
    static NSRegularExpression *regionRegex;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        regionRegex = [NSRegularExpression regularExpressionWithPattern:@"^[a-z]{2}$" options:0 error:nil];
    });
    NSString *region = NSLocale.currentLocale.countryCode.lowercaseString;
    if (!region || ![regionRegex rangeOfFirstMatchInString:region options:0 range:NSMakeRange(0, region.length)].length) return @"us";
    return region;
}

static NSString *searchURLForStorefront(NSString *storefront) {
    return [NSString stringWithFormat:@"https://amp-api.music.apple.com/v1/catalog/%@/search", storefront];
}

// Main queue only. NSNull is kept for an album or artist that has nothing.
static NSMutableDictionary<NSString *, id> *sg_kept;
static NSMutableArray<NSString *> *sg_keptOrder;
static NSUInteger sg_logoBytes;
static const NSUInteger kKeptEntries = 200, kLogoBytes = 16 * 1024 * 1024, kAlbumAnswers = 200;
static NSMutableDictionary<NSString *, NSMutableArray *> *sg_waiting;
static NSMutableArray<void (^)(NSString *)> *sg_tokenWaiting;
static NSMutableSet<NSString *> *sg_catalogDiagnostics;

// Only metadata decisions call this, never a layout or playback tick.
static void catalogDiagnostic(NSString *identity, NSString *event, NSString *detail) {
    if (SGLogFirst(&sg_catalogDiagnostics, [NSString stringWithFormat:@"%@\n%@", identity, event]))
        SGLog(@"catalog %@: %@", identity, detail);
}

// An album's answer, its clip's address or that it has none, kept on disk so that an album opened before starts at
// once after a relaunch, without the token and the search. Older answers are asked again.
static const NSTimeInterval kAlbumAnswerLife = 7 * 24 * 3600;

static NSURL *albumAnswersFile(void) {
#ifdef SG_MOTION_TEST_STORE
    extern NSURL *SGMotionTestAlbumAnswersFile(void);
    return SGMotionTestAlbumAnswersFile();
#else
    return [SGDataRoot(NSCachesDirectory) URLByAppendingPathComponent:@"Motion/album answers.plist"];
#endif
}

// Key to {url: the address, "" for none; at: when it was asked}.
static NSMutableDictionary<NSString *, NSDictionary *> *sg_albumAnswers;
// Bumped by each clear (main). A lookup that began in an earlier generation is delivered to its own callers but kept nowhere.
static NSUInteger sg_generation;
// Set by a clear that ran before the first lookup: the file on disk is gone, so the launch must not read it.
static BOOL sg_answersCleared;

// Every read and write of the answers file runs here, in order.
static dispatch_queue_t albumQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("spotifyglass.motion.albumAnswers", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static NSUInteger logoBytes(id value) {
    if (![value isKindOfClass:UIImage.class]) return 0;
    CGImageRef image = [value CGImage];
    return image ? CGImageGetBytesPerRow(image) * CGImageGetHeight(image) : 0;
}

static void keepValue(NSString *key, id value) {
    id previous = sg_kept[key];
    sg_logoBytes -= logoBytes(previous);
    [sg_kept removeObjectForKey:key];
    [sg_keptOrder removeObject:key];
    NSUInteger bytes = logoBytes(value);
    if (bytes > kLogoBytes) return; // still delivered to the caller, never retained by the catalog
    while (sg_keptOrder.count && (sg_kept.count >= kKeptEntries || bytes > kLogoBytes - sg_logoBytes)) {
        NSString *oldest = sg_keptOrder.firstObject;
        sg_logoBytes -= logoBytes(sg_kept[oldest]);
        [sg_kept removeObjectForKey:oldest];
        [sg_keptOrder removeObjectAtIndex:0];
    }
    sg_kept[key] = value ?: NSNull.null;
    sg_logoBytes += bytes;
    [sg_keptOrder addObject:key];
}

static void pruneAlbumAnswers(void) {
    NSDate *now = NSDate.date;
    for (NSString *key in sg_albumAnswers.allKeys) {
        if ([now timeIntervalSinceDate:sg_albumAnswers[key][@"at"]] > kAlbumAnswerLife)
            [sg_albumAnswers removeObjectForKey:key];
    }
    if (sg_albumAnswers.count <= kAlbumAnswers) return;
    NSArray *oldest = [sg_albumAnswers.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return [sg_albumAnswers[a][@"at"] compare:sg_albumAnswers[b][@"at"]];
    }];
    NSUInteger excess = oldest.count - kAlbumAnswers;
    for (NSUInteger i = 0; i < excess; i++) [sg_albumAnswers removeObjectForKey:oldest[i]];
}

static void saveAlbumAnswers(void) {
    // Catalog answers arrive on main. Keep its dictionary there, but serialize
    // immutable snapshots off main in order so an older write cannot win.
    NSDictionary *answers = [sg_albumAnswers copy];
    NSURL *file = albumAnswersFile();
    dispatch_async(albumQueue(), ^{
        [NSFileManager.defaultManager createDirectoryAtURL:file.URLByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [answers writeToURL:file atomically:YES];
    });
}

static BOOL isBoolean(id value) {
    return [value isKindOfClass:NSNumber.class] &&
           CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
}

static BOOL isStillAnswer(id value) {
    return isBoolean(value) && ![value boolValue];
}

static void discardAlbumAnswer(NSString *key, id records) {
    if (!records || sg_kept[key] != records) return;
    [sg_kept removeObjectForKey:key];
    [sg_keptOrder removeObject:key];
    [sg_albumAnswers removeObjectForKey:key];
    saveAlbumAnswers();
}

static void keepAlbumAnswer(NSString *key, id value, NSString *scopeURI) {
    if ([value isKindOfClass:NSArray.class])
        sg_albumAnswers[key] = @{@"records": value, @"at": NSDate.date};
    else if ([value isKindOfClass:NSURL.class])
        sg_albumAnswers[key] = scopeURI ? @{@"url": [value absoluteString], @"at": NSDate.date, @"scopeURI":scopeURI}
                                       : @{@"url": [value absoluteString], @"at": NSDate.date};
    else if (isStillAnswer(value))
        sg_albumAnswers[key] = @{@"url": @"", @"identified": @YES, @"at": NSDate.date};
    else
        return;
    pruneAlbumAnswers();
    saveAlbumAnswers();
}

static BOOL validStoredAnswer(NSString *key, NSDictionary *answer);

static void setUp(void) {
    if (sg_kept) return;
    NSURL *file = albumAnswersFile();
    if (!file) return;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sg_kept = [NSMutableDictionary dictionary];
        sg_keptOrder = [NSMutableArray array];
        sg_albumAnswers = [NSMutableDictionary dictionary];
        NSDictionary *stored = sg_answersCleared ? nil : [NSDictionary dictionaryWithContentsOfURL:file];
        for (NSString *key in stored) {
            NSDictionary *answer = stored[key];
            NSDate *at = [answer isKindOfClass:NSDictionary.class] ? answer[@"at"] : nil;
            if (![at isKindOfClass:NSDate.class] || -at.timeIntervalSinceNow > kAlbumAnswerLife) continue;
            if (!validStoredAnswer(key, answer)) continue;
            sg_albumAnswers[key] = answer;
        }
        pruneAlbumAnswers();
        for (NSString *key in sg_albumAnswers) {
            NSString *url = sg_albumAnswers[key][@"url"];
            keepValue(key, sg_albumAnswers[key][@"records"] ?: (url.length ? [NSURL URLWithString:url] : (id)@NO));
        }
        sg_waiting = [NSMutableDictionary dictionary];
        sg_tokenWaiting = [NSMutableArray array];
    });
}

static id dig(id value, NSString *path) {
    for (NSString *key in [path componentsSeparatedByString:@"/"]) {
        if (![value isKindOfClass:NSDictionary.class]) return nil;
        value = value[key];
    }
    return value;
}

static NSString *textOf(NSData *data) {
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}

#import "Shared/AnimatedArtwork/SGMotionCatalogNames.inc"

#import "Shared/AnimatedArtwork/SGMotionCatalogMatching.inc"

#import "Shared/AnimatedArtwork/SGMotionCatalogPlaylists.inc"

#import "Shared/AnimatedArtwork/SGMotionCatalogTransport.inc"

#pragma mark - token

static NSDictionary *claimsOf(NSString *jwt) {
    NSArray<NSString *> *parts = [jwt isKindOfClass:NSString.class] ? [jwt componentsSeparatedByString:@"."] : nil;
    if (parts.count != 3) return nil;
    NSMutableString *payload = [[[parts[1] stringByReplacingOccurrencesOfString:@"-" withString:@"+"]
                                 stringByReplacingOccurrencesOfString:@"_" withString:@"/"] mutableCopy];
    while (payload.length % 4) [payload appendString:@"="];
    NSData *data = [[NSData alloc] initWithBase64EncodedString:payload options:0];
    id claims = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    return [claims isKindOfClass:NSDictionary.class] ? claims : nil;
}

static BOOL usable(NSString *jwt) {
    id expiry = claimsOf(jwt)[@"exp"];
    return [expiry isKindOfClass:NSNumber.class] && [expiry doubleValue] - NSDate.date.timeIntervalSince1970 > kTokenMargin;
}

// The script holds several JWTs; the web player's own is the one the catalog takes.
static NSString *tokenIn(NSData *script) {
    NSString *text = textOf(script);
    if (!text) return nil;
    static NSRegularExpression *jwt;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        jwt = [NSRegularExpression regularExpressionWithPattern:@"eyJ[A-Za-z0-9_-]+\\.eyJ[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+" options:0 error:nil];
    });
    for (NSTextCheckingResult *match in [jwt matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        NSString *candidate = [text substringWithRange:match.range];
        if ([claimsOf(candidate)[@"iss"] isEqual:@"AMPWebPlay"]) return candidate;
    }
    return nil;
}

// The script's name carries a hash that changes with every web player release, so the page names it.
static void readToken(void (^done)(NSString *token)) {
    NSURL *browse = [NSURL URLWithString:kBrowse];
    fetch(requestFor(browse), ^id(NSData *data) {
        NSString *html = textOf(data);
        if (!html) return nil;
        static NSRegularExpression *scriptPath;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            scriptPath = [NSRegularExpression regularExpressionWithPattern:@"/assets/index[^\"'\\s>]*\\.js" options:0 error:nil];
        });
        NSRange path = [scriptPath rangeOfFirstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
        return path.location == NSNotFound ? nil : [NSURL URLWithString:[html substringWithRange:path] relativeToURL:browse].absoluteURL;
    }, ^(NSURL *script, NSInteger status) {
        if (!script) {
            SGLog(@"motion: no web player script on the browse page (%ld)", (long)status);
            done(nil);
            return;
        }
        fetch(requestFor(script), ^id(NSData *data) { return tokenIn(data); }, ^(NSString *token, NSInteger scriptStatus) {
            SGLog(@"motion: token %@ in %@", token ? @"found" : @"not found", script.lastPathComponent);
            done(token);
        });
    });
}

static void withToken(void (^use)(NSString *token)) {
    NSString *stored = [NSUserDefaults.standardUserDefaults stringForKey:kTokenKey];
    if (usable(stored)) {
        use(stored);
        return;
    }
    [sg_tokenWaiting addObject:[use copy]];
    if (sg_tokenWaiting.count > 1) return;
    readToken(^(NSString *token) {
        if (token) [NSUserDefaults.standardUserDefaults setObject:token forKey:kTokenKey];
        NSArray<void (^)(NSString *)> *waiting = [sg_tokenWaiting copy];
        [sg_tokenWaiting removeAllObjects];
        for (void (^waiter)(NSString *) in waiting) waiter(token);
    });
}

// Another request may have read a new token since this one was sent; that one stays.
static void forgetToken(NSString *token) {
    if ([[NSUserDefaults.standardUserDefaults stringForKey:kTokenKey] isEqualToString:token])
        [NSUserDefaults.standardUserDefaults removeObjectForKey:kTokenKey];
}

#pragma mark - catalog

// After a 403 or a 429 the catalog is left alone this long: each lookup meanwhile finds nothing at once and is
// not kept, so it is asked again once the pause is over. Without it every skip sent a search to a catalog that
// had said to stop.
static const NSTimeInterval kCatalogPause = 600;
static NSDate *sg_catalogPausedUntil;

static NSString *escaped(NSString *value) {
    NSCharacterSet *unreserved = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    return [value stringByAddingPercentEncodingWithAllowedCharacters:unreserved] ?: @"";
}

// Keep the catalog envelope so relationship consumers can follow `next`.
// Status is HTTP or zero on transport/unavailability failure. A refused token is read again once.
static void askCatalogJSON(NSString *address, BOOL renew, void (^done)(NSDictionary *json, NSInteger status)) {
    if (sg_catalogPausedUntil.timeIntervalSinceNow > 0) {
        dispatch_async(dispatch_get_main_queue(), ^{ done(nil, 0); });
        return;
    }
    withToken(^(NSString *token) {
        if (!token) {
            done(nil, 0);
            return;
        }
        NSMutableURLRequest *request = requestFor([NSURL URLWithString:address]);
        [request setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
        // The catalog refuses the web player's token without the web player's origin.
        [request setValue:@"https://music.apple.com" forHTTPHeaderField:@"Origin"];
        fetch(request, ^id(NSData *data) {
            id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            return [json isKindOfClass:NSDictionary.class] ? json : nil;
        }, ^(NSDictionary *found, NSInteger status) {
            if (status == 401 && renew) {
                SGLog(@"motion: token refused, reading it again");
                forgetToken(token);
                askCatalogJSON(address, NO, done);
                return;
            }
            if (status == 403 || status == 429) {
                sg_catalogPausedUntil = [NSDate dateWithTimeIntervalSinceNow:kCatalogPause];
                SGLog(@"motion: the catalog answered %ld, not asked for %.0f minutes", (long)status, kCatalogPause / 60);
            }
            done(found, status);
        });
    });
}

static void askCatalog(NSString *address, NSString *path, BOOL renew, void (^done)(NSArray *, BOOL)) {
    askCatalogJSON(address, renew, ^(NSDictionary *json, NSInteger status) {
        BOOL answered = status == 200 && json != nil;
        id found = dig(json, path);
        done(answered ? ([found isKindOfClass:NSArray.class] ? found : @[]) : nil, answered);
    });
}

// `found` is the search's results of that type.
static void searchInStorefront(NSString *storefront, NSString *type, NSString *term, NSString *extend, BOOL renew, void (^done)(NSArray *found, BOOL answered)) {
    NSString *address = [NSString stringWithFormat:@"%@?term=%@&types=%@&limit=10&extend=%@", searchURLForStorefront(storefront), escaped(term), type, extend];
    askCatalog(address, [NSString stringWithFormat:@"results/%@/data", type], renew, done);
}

static void search(NSString *type, NSString *term, NSString *extend, BOOL renew, void (^done)(NSArray *found, BOOL answered)) {
    searchInStorefront(@"us", type, term, extend, renew, done);
}

// Runs `look` once per key and launch. `look` calls `answer` exactly once; `keep` is NO for a failure
// worth asking again.
static void lookUpWithStatus(NSString *key, void (^done)(id value, BOOL definitive), void (^look)(void (^answer)(id value, BOOL keep))) {
    setUp();
    if (!sg_kept) { done(nil, NO); return; }
    id kept = sg_kept[key];
    if (kept) {
        done(kept == NSNull.null ? nil : kept, YES);
        return;
    }
    NSMutableArray *waiting = sg_waiting[key];
    if (waiting) {
        [waiting addObject:[done copy]];
        return;
    }
    NSMutableArray *callers = [NSMutableArray arrayWithObject:[done copy]];
    sg_waiting[key] = callers;
    NSUInteger generation = sg_generation;
    look(^(id value, BOOL keep) {
        // After a clear this answer is old: it keeps nothing and its callers are not in sg_waiting any more.
        if (generation == sg_generation) {
            if (keep) keepValue(key, value);
            if (keep && (([key hasPrefix:@"album\n"] && (isStillAnswer(value) || [value isKindOfClass:NSURL.class]))
                      || (([key hasPrefix:@"album-records\n"] || [key hasPrefix:@"artist-albums\n"]) &&
                          [value isKindOfClass:NSArray.class]))) keepAlbumAnswer(key, value, nil);
            [sg_waiting removeObjectForKey:key];
        }
        for (void (^caller)(id, BOOL) in [callers copy]) caller(value, keep);
    });
}

static void lookUp(NSString *key, void (^done)(id value), void (^look)(void (^answer)(id value, BOOL keep))) {
    lookUpWithStatus(key, ^(id value, BOOL definitive) { done(value); }, look);
}

#pragma mark - album covers

// Both consumers join this lookup, even when notes are requested before motion
// or motion is disabled. The complete search result preserves edition ambiguity.
static NSString *albumRecordsKeyInStorefront(NSString *storefront, NSString *artist, NSString *album) {
    return [NSString stringWithFormat:@"album-records\nartwork\n%@\n%@\n%@", storefront, SGMotionNameKey(artist), SGMotionNameKey(album)];
}

static void albumRecordsInStorefront(NSString *storefront, NSString *artist, NSString *album, void (^done)(NSArray *records)) {
    NSString *key = albumRecordsKeyInStorefront(storefront, artist, album);
    setUp();
    catalogDiagnostic([NSString stringWithFormat:@"notes %@ by %@", album, artist], @"lookup",
        [NSString stringWithFormat:@"shared record lookup=%@", sg_kept[key] ? @"cached" : sg_waiting[key] ? @"in flight" : @"absent; search"]);
    lookUp(key, done, ^(void (^answer)(id, BOOL)) {
        searchInStorefront(storefront, @"albums", [NSString stringWithFormat:@"%@ %@", artist, SGMotionSearchName(album)],
                           @"editorialVideo,editorialArtwork,editorialNotes", YES, ^(NSArray *found, BOOL answered) { answer(found, answered); });
    });
}

static void albumRecords(NSString *artist, NSString *album, void (^done)(NSArray *records)) {
    albumRecordsInStorefront(@"us", artist, album, done);
}

void SGMotionAlbumNotes(NSString *artist, NSString *album, NSDictionary *edition, void (^done)(NSDictionary *notes)) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGMotionAlbumNotes(artist, album, edition, done); });
        return;
    }
    if (!SGMotionNameKey(artist).length || !SGMotionNameKey(album).length) { done(nil); return; }
    setUp();
    NSUInteger generation = sg_generation;
    NSString *storefront = deviceStorefront();
    albumRecordsInStorefront(storefront, artist, album, ^(NSArray *records) {
        if (generation != sg_generation || !records) { done(nil); return; }
        BOOL conclusiveMiss = NO;
        NSDictionary *notes = albumNotesIn(records, artist, album, edition, &conclusiveMiss);
        if (notes || !conclusiveMiss || [storefront isEqualToString:@"us"]) {
            done(notes);
            return;
        }
        albumRecordsInStorefront(@"us", artist, album, ^(NSArray *usRecords) {
            if (generation != sg_generation) { done(nil); return; }
            done(SGMotionAlbumNotesIn(usRecords, artist, album, edition));
        });
    });
}

#import "Shared/AnimatedArtwork/SGMotionCatalogCovers.inc"

#import "Shared/AnimatedArtwork/SGMotionCatalogEditions.inc"

// Search by release rather than performer: a contributor's name can push the entire
// soundtrack out of Apple's ten album hits. Share the track list across all its songs.
static const NSUInteger kCoverSearchLimit = 10;
static void songCoverRecordsInStorefront(NSString *storefront, NSString *term, void (^done)(NSArray *records)) {
    NSString *key = [NSString stringWithFormat:@"cover-tracks\n%@\n%@", storefront, coverKey(term)];
    lookUp(key, done, ^(void (^answer)(id, BOOL)) {
        NSString *url = [NSString stringWithFormat:@"%@?term=%@&types=albums&limit=%lu&extend=editorialVideo"
            "&include%%5Balbums%%5D=tracks&fields%%5Bsongs%%5D=name,artistName&fields%%5Balbums%%5D=name,artistName,isSingle,editorialVideo,releaseDate,trackCount,contentRating", searchURLForStorefront(storefront), escaped(term), (unsigned long)kCoverSearchLimit];
        askCatalog(url, @"results/albums/data", YES, ^(NSArray *records, BOOL answered) { answer(records, answered); });
    });
}

static void masterFile(NSString *video, CGFloat pixels, void (^done)(NSURL *)) {
    lookUp([NSString stringWithFormat:@"master\n%@\n%g", video, pixels], done,
           ^(void (^resolve)(id, BOOL)) { wholeFileOf([NSURL URLWithString:video], pixels, resolve); });
}

// The player and the album page have separately composed tall movies. A title
// match alone must never replace the release already proved by the player.
static void pageDetailInStorefront(NSString *store, NSString *artist, NSString *album, NSURL *address,
                                   CGFloat pixels, void (^done)(NSDictionary *)) {
    NSUInteger generation = sg_generation;
    albumRecordsInStorefront(store, artist, album, ^(NSArray *records) {
        if (generation != sg_generation || !records) { done(nil); return; }
        void (^miss)(void) = ^{
            if ([store isEqual:@"us"]) done(nil);
            else pageDetailInStorefront(@"us", artist, album, address, pixels, done);
        };
        NSMutableDictionary *details = [NSMutableDictionary dictionary];
        NSString *title = coverKey(album);
        for (id record in records) {
            if (!sameRelease(record, title)) continue;
            id videos = dig(record, @"attributes/editorialVideo");
            NSString *master = videoOf(videos);
            id detail = dig(videos, @"motionDetailTall");
            id video = dig(detail, @"video");
            if (master && [video isKindOfClass:NSString.class] && [video length]) details[master] = detail;
        }
        if (!details.count) { miss(); return; }
        __block NSUInteger remaining = details.count;
        for (NSString *master in details) {
            if (!remaining) break;
            masterFile(master, pixels, ^(NSURL *remote) {
                if (!remaining) return;
                if (generation == sg_generation && ![remote isEqual:address]) {
                    if (!--remaining) miss();
                    return;
                }
                remaining = 0;
                done(generation == sg_generation ? details[master] : nil);
            });
        }
    });
}

static BOOL validBackground(NSString *hex) {
    return [hex isKindOfClass:NSString.class] && hex.length == 6 &&
        [hex rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"].invertedSet].location == NSNotFound;
}

static BOOL validStoredURL(id value) {
    NSURL *url = [value isKindOfClass:NSString.class] ? [NSURL URLWithString:value] : nil;
    return [url.scheme isEqual:@"https"] && url.host.length && !url.user && !url.password;
}

static BOOL validStoredAnswer(NSString *key, NSDictionary *answer) {
    id records = answer[@"records"];
    if ([key hasPrefix:@"album\n"]) {
        if (records || (answer[@"scopeURI"] && !SGSpotifyValidURI(answer[@"scopeURI"], @"album"))) return NO;
        return validStoredURL(answer[@"url"]) ||
            ([answer[@"url"] isEqual:@""] && isBoolean(answer[@"identified"]) && [answer[@"identified"] boolValue]);
    }
    if (answer[@"url"] || ![records isKindOfClass:NSArray.class]) return NO;
    for (id record in records) if (![record isKindOfClass:NSDictionary.class]) return NO;
    if ([key hasPrefix:@"album-records\n"]) return YES;
    if ([key hasPrefix:@"artist-albums\n"]) {
        for (id record in records) {
            id name = dig(record, @"attributes/name");
            if (![name isKindOfClass:NSString.class] || ![name length]) return NO;
        }
        return YES;
    }
    if ([records count] != 1) return NO;
    NSDictionary *record = [records firstObject];
    if ([key hasPrefix:@"page-detail\n"]) return validStoredURL(record[@"url"]) && validBackground(record[@"bgColor"]);
    if (![key hasPrefix:@"page-still\n"] || !isBoolean(record[@"identified"])) return NO;
    NSDictionary *facts = record[@"facts"];
    if (![facts isKindOfClass:NSDictionary.class] || ![facts[@"artists"] isKindOfClass:NSArray.class]) return NO;
    for (id name in facts[@"artists"]) if (![name isKindOfClass:NSString.class] || ![name length]) return NO;
    for (NSString *field in @[@"year", @"tracks"]) {
        id n = facts[field];
        if (!positiveIntegerCount(n) && (![n isEqual:@0] || isStillAnswer(n))) return NO;
    }
    return YES;
}

static UIColor *detailBackground(NSDictionary *artwork) {
    NSString *hex = dig(artwork, @"bgColor");
    if (!validBackground(hex)) return nil;
    unsigned rgb = (unsigned)strtoul(hex.UTF8String, NULL, 16);
    return [UIColor colorWithRed:(rgb >> 16) / 255.0 green:((rgb >> 8) & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
}

static NSString *pageDetailKey(NSString *album, NSURL *address, CGFloat pixels) {
    return [NSString stringWithFormat:@"page-detail\n%@\n%@\n%g\n%@", deviceStorefront(), coverKey(album), pixels, address.absoluteString];
}

void SGMotionPageDetail(NSString *artist, NSString *album, NSURL *address, CGFloat pixels,
                        void (^done)(NSURL *, UIColor *)) {
    setUp();
    NSUInteger generation = sg_generation;
    NSString *key = pageDetailKey(album, address, pixels);
    NSArray *cached = sg_kept[key];
    void (^deliver)(NSURL *, NSDictionary *) = ^(NSURL *url, NSDictionary *preview) {
        if (!url || generation != sg_generation) { done(nil, nil); return; }
        UIColor *background = detailBackground(preview);
        void (^finish)(NSURL *) = ^(NSURL *file) {
            if (generation != sg_generation) { done(nil, nil); return; }
            if (background && !sg_kept[key]) {
                NSArray *answer = @[@{@"url":url.absoluteString, @"bgColor":preview[@"bgColor"]}];
                keepValue(key, answer);
                keepAlbumAnswer(key, answer, nil);
            }
            done(file, background);
        };
        if ([url isEqual:address]) { finish(nil); return; }
        SGMotionRequestFile(url, ^(NSURL *file) {
            if (file) finish(file);
            else {
                discardAlbumAnswer(key, cached);
                done(nil, nil);
            }
        });
    };
    NSDictionary *saved = cached.firstObject;
    if (saved) { deliver([NSURL URLWithString:saved[@"url"]], saved); return; }
    void (^resolve)(NSDictionary *) = ^(NSDictionary *detail) {
        if (!detail) { done(nil, nil); return; }
        masterFile(detail[@"video"], pixels, ^(NSURL *url) {
            deliver(url, detail[@"previewFrame"]);
        });
    };
    NSDictionary *identified = sg_kept[[@"identified-" stringByAppendingString:key]];
    if (identified) resolve(identified);
    else pageDetailInStorefront(deviceStorefront(), artist, album, address, pixels, resolve);
}

#import "Shared/AnimatedArtwork/SGMotionCatalogIdentifiers.inc"

#import "Shared/AnimatedArtwork/SGMotionCatalogRows.inc"

// Cache values: URL for a clip, @NO for an identified release without video, nil for no match.
// `year`, when given, holds the title search to Apple's releases of that year (inYear) and keeps its answers apart.
// Only clips survive changes to the edition matching rules.
static NSString *releaseTitleKey(NSString *storefront, NSString *artistKey, NSString *albumKey) {
    NSString *base = [NSString stringWithFormat:@"album\n8\n%@\n%@\n%@", storefront, artistKey, albumKey];
    if (sg_kept[base]) return base;
    if ([storefront isEqualToString:@"us"]) {
        for (NSString *version in @[@"7", @"6", @"5", @"4"]) {
            NSString *legacy = [NSString stringWithFormat:@"album\n%@\n%@\n%@", version, artistKey, albumKey];
            if ([sg_kept[legacy] isKindOfClass:NSURL.class]) return legacy;
        }
    }
    return base;
}

static NSString *yearKey(NSString *title, NSNumber *year) {
    return year ? [title stringByAppendingFormat:@"\nyear\n%@", year] : title;
}

static NSString *editionKeyForTracks(NSString *title, NSNumber *tracks) {
    return [title stringByAppendingFormat:@"\ntracks\n%@", tracks];
}

static id cachedTitle(NSString *storefront, NSString *k, NSString *b, NSNumber *tracks, BOOL needsSong) {
    NSString *baseKey = editionKeyForTracks(b, tracks), *songKey = editionKeyForTracks(k, tracks);
    id baseEdition = sg_kept[baseKey];
    if (needsSong && baseEdition == NSNull.null) baseEdition = nil;
    id kept = sg_kept[k] ?: baseEdition ?: sg_kept[songKey] ?: (needsSong && isStillAnswer(sg_kept[b]) ? sg_kept[b] : nil);
    if (kept || ![storefront isEqualToString:@"us"]) return kept;
    NSString *titlePrefix = @"album\n8\nus\n";
    NSString *songPrefix = @"album\nsong11\nus\n";
    for (NSString *scoped in @[k, baseKey, songKey]) {
        NSArray<NSString *> *oldPrefixes = nil;
        NSString *prefix = nil;
        if ([scoped hasPrefix:titlePrefix]) { prefix = titlePrefix; oldPrefixes = @[@"album\n7\n", @"album\n6\n"]; }
        else if ([scoped hasPrefix:songPrefix]) { prefix = songPrefix; oldPrefixes = @[@"album\nsong10\n", @"album\nsong9\n"]; }
        else continue;
        NSString *tail = [scoped substringFromIndex:prefix.length];
        for (NSString *oldPrefix in oldPrefixes) {
            id old = sg_kept[[oldPrefix stringByAppendingString:tail]];
            if ([old isKindOfClass:NSURL.class]) return old;
        }
    }
    return nil;
}

static SGMotionTicket *requestCover(NSString *artist, NSString *album, NSString *song, NSString *albumURI, NSString *trackURI, BOOL titleOnly, NSNumber *year, BOOL persistAnswer, CGFloat pixels, void (^done)(NSURL *, BOOL identified)) {
    SGMotionTicket *ticket = [SGMotionTicket new];
    NSString *artistKey = coverKey(artist), *albumKey = coverKey(album), *songKey = coverKey(song);
    // A legacy URL (or miss) was decided with editions collapsed and no track evidence; a "2" miss could
    // be an EP that Apple Music names with " - EP", a "3" miss a single it names with " - Single".
    // "4" and "song7" misses were decided before a name matched by its words alone (sameRelease), "song8" ones before the
    // track count told same-named editions apart, "7" and "song10" ones before storefront/artist/song disambiguation:
    // only legacy clips survive rule changes.
    setUp();
    NSString *storefront = deviceStorefront();
    NSString *base = releaseTitleKey(storefront, artistKey, albumKey);
    BOOL wantsIdentifiers = !titleOnly && SGSpotifyValidURI(albumURI, @"album") && SGMotionAppleMusicOn();
    BOOL needsSong = songKey.length && ![sg_kept[base] isKindOfClass:NSURL.class];
    // Older song-level misses could also mean the track identified a release without video, so only the clips
    // kept under the older key are still read.
    NSString *key = base;
    if (needsSong) {
        NSString *songPart = [NSString stringWithFormat:@"%@\n%@\n%@", artistKey, albumKey, songKey];
        key = [NSString stringWithFormat:@"album\nsong11\n%@\n%@", storefront, songPart];
        if ([storefront isEqualToString:@"us"] && (!sg_kept[key] || sg_kept[key] == NSNull.null)) {
            for (NSString *prefix in @[@"album\nsong10\n", @"album\nsong9\n", @"album\nsong8\n", @"album\nsong7\n", @"album\nsong4\n"]) {
                NSString *older = [prefix stringByAppendingString:songPart];
                if ([sg_kept[older] isKindOfClass:NSURL.class]) { key = older; break; }
            }
        }
    }
    NSUInteger generation = sg_generation;
    // The remote file is what is kept: the store may drop its local copy later in the launch.
    void (^deliver)(id, BOOL) = ^(id remote, BOOL verified) {
        NSURL *address = [remote isKindOfClass:NSURL.class] ? remote : nil;
        // Even a nil file request takes another main-queue turn. A cached page still can lay out now.
        if (titleOnly && !address && !verifiedClip(albumURI)) {
            done(nil, generation == sg_generation && isStillAnswer(remote));
            return;
        }
        SGMotionIdentifierOutcome result = verified ? SGMotionIdentifierClip : remote ? SGMotionIdentifierKnownTitle : SGMotionIdentifierMiss;
        deliverCoverFile(albumURI, generation, ticket, address, result, ^(NSURL *file, SGMotionIdentifierOutcome outcome) {
            done(file, outcome == SGMotionIdentifierKnownTitle || outcome == SGMotionIdentifierClip);
        });
    };
    NSURL *verified = verifiedClip(albumURI);
    if (verified) {
        deliver(verified, NO);
        return ticket;
    }
    if (!artistKey.length || !albumKey.length) {
        deliver(nil, NO);
        return ticket;
    }
    if (!year) {
        if (wantsIdentifiers) {
            if ([sg_kept[key] isKindOfClass:NSURL.class]) {
                deliver(sg_kept[key], NO);
                return ticket;
            }
        } else if (sg_kept[key] && sg_kept[key] != NSNull.null) {
            deliver(sg_kept[key], NO);
            return ticket;
        } else if (needsSong && isStillAnswer(sg_kept[base])) {
            deliver(sg_kept[base], NO);
            return ticket;
        }
    }
    void (^byTitle)(NSNumber *, BOOL) = ^(NSNumber *wantYear, BOOL persist) {
        if (verifiedClip(albumURI)) { deliver(nil, NO); return; }
        // A year-held search is its own answer, never one kept from a search of every year, nor kept for one.
        NSString *k = yearKey(key, wantYear);
        NSString *b = yearKey(base, wantYear);
        // Where several of Apple's releases have the title, the answer is kept for Spotify's track count (0: unknown), so
        // one edition's never stands for another's, nor one decided without the count for one with it.
        NSNumber *tracks = albumFact(albumURI, @"tracks") ?: @0;
        id kept = cachedTitle(storefront, k, b, tracks, needsSong);
        if (kept) { deliver(kept == NSNull.null ? nil : kept, NO); return; }
        // A header (or its notes) may already have fetched the title's records. They are a title's evidence, so they
        // answer only where a title search would: after the identifiers, never in their place.
        NSArray *knownRecords = wantYear ? nil : sg_kept[albumRecordsKeyInStorefront(storefront, artist, album)];
        if ([knownRecords isKindOfClass:NSArray.class]) {
            NSUInteger matches;
            NSString *video = coverVideo(knownRecords, albumKey, artistKey, nil, NO, tracks, &matches, NULL, NULL);
            if (matches == 1) {
                if (video && !ticket.cancelled) masterFile(video, pixels, ^(NSURL *remote) { deliver(remote, NO); });
                else if (!ticket.cancelled) deliver(@NO, NO);
                return;
            }
        }
        // Raw records and playlists still coalesce. Selection belongs to this URI:
        // its verified clip must neither satisfy nor suppress another edition's search.
        __block BOOL several = NO;
        void (^resolveVideo)(NSString *, BOOL, BOOL, BOOL) = ^(NSString *video, BOOL answered, BOOL albumMatch, BOOL songMatch) {
            if (ticket.cancelled) return;
            void (^finish)(NSURL *) = ^(NSURL *file) {
                id result = file ?: (albumMatch || songMatch ? (id)@NO : nil);
                // Don't publish a losing title answer (and don't put the winner in a
                // title key shared with other Spotify releases).
                if (persist && answered && (!video || file) && generation == sg_generation && !verifiedClip(albumURI)) {
                    NSString *cacheKey = needsSong && albumMatch ? b : k;
                    if (several) cacheKey = editionKeyForTracks(cacheKey, tracks);
                    keepValue(cacheKey, result);
                    keepAlbumAnswer(cacheKey, result, (several || wantYear) && (!needsSong || albumMatch) ? albumURI : nil);
                }
                deliver(result, NO);
            };
            if (video && generation == sg_generation) masterFile(video, pixels, finish);
            else finish(nil);
        };
        BOOL (^select)(NSArray *, BOOL, BOOL) = ^BOOL(NSArray *found, BOOL allowSingles, BOOL allowUSFallback) {
            if (ticket.cancelled) return YES;
            if (generation != sg_generation) { deliver(nil, NO); return YES; }
            if (verifiedClip(albumURI)) { deliver(nil, NO); return YES; }
            if (!found) { resolveVideo(nil, NO, NO, NO); return YES; }
            NSArray *records = inYear(found, wantYear);
            NSUInteger albums = 0, songs = 0;
            several = NO;
            NSArray *ambiguous = nil;
            NSString *video = coverVideo(records, albumKey, artistKey, nil, NO, tracks, &albums, &several, &ambiguous);
            if (albums > 1 && needsSong && ambiguous.count > 1) {
                NSMutableArray *narrowed = [NSMutableArray array];
                BOOL conclusive = YES;
                for (id record in ambiguous) {
                    if (containsSong(record, songKey, artistKey)) [narrowed addObject:record];
                    else if (!hasCompleteTrackList(record)) { conclusive = NO; break; }
                }
                if (conclusive && narrowed.count == 1) {
                    albums = 0;
                    songs = 1;
                    video = videoOf(dig(narrowed.firstObject, @"attributes/editorialVideo"));
                }
            }
            if (!albums && !songs && needsSong) video = coverVideo(records, albumKey, artistKey, songKey, NO, tracks, &songs, &several, NULL);
            if (!albums && !songs && allowSingles) {
                video = coverVideo(records, albumKey, artistKey, nil, YES, tracks, &albums, &several, NULL);
                if (!albums && needsSong) video = coverVideo(records, albumKey, artistKey, songKey, YES, tracks, &songs, &several, NULL);
            }
            if (!albums && !songs && (!allowSingles || allowUSFallback)) return NO;
            resolveVideo(video, YES, albums == 1, songs == 1);
            return YES;
        };
        __block void (^tryStorefront)(NSString *, BOOL);
        tryStorefront = ^(NSString *sf, BOOL canFallbackToUS) {
            if (ticket.cancelled) { tryStorefront = nil; return; }
            void (^finishFallback)(void) = ^{
                if (ticket.cancelled) { tryStorefront = nil; return; }
                if (canFallbackToUS && generation == sg_generation) {
                    void (^next)(NSString *, BOOL) = tryStorefront;
                    tryStorefront = nil;
                    next(@"us", NO);
                } else {
                    tryStorefront = nil;
                    deliver(nil, NO);
                }
            };
            if (needsSong) {
                songCoverRecordsInStorefront(sf, album, ^(NSArray *found) {
                    if (ticket.cancelled) { tryStorefront = nil; return; }
                    NSString *term = [NSString stringWithFormat:@"%@ %@", artist, SGMotionSearchName(album)];
                    BOOL canRetry = found != nil && generation == sg_generation && ![coverKey(term) isEqual:coverKey(album)];
                    if (select(found, !canRetry, canFallbackToUS)) { tryStorefront = nil; return; }
                    if (canRetry) {
                        // Title-only ranking can omit an ordinary album that the qualified search finds.
                        songCoverRecordsInStorefront(sf, term, ^(NSArray *narrow) {
                            if (ticket.cancelled) { tryStorefront = nil; return; }
                            if (select(narrow, YES, canFallbackToUS)) tryStorefront = nil;
                            else finishFallback();
                        });
                    } else finishFallback();
                });
            } else {
                albumRecordsInStorefront(sf, artist, album, ^(NSArray *found) {
                    if (ticket.cancelled) { tryStorefront = nil; return; }
                    if (select(found, YES, canFallbackToUS)) tryStorefront = nil;
                    else finishFallback();
                });
            }
        };
        tryStorefront(storefront, ![storefront isEqualToString:@"us"]);
    };
    // The album's identifiers first: they name the very release, where a title can name another of the same name (the
    // 2016 "Moana (Original Motion Picture Soundtrack)" and the 2026 film's). A clip they find is the answer. A still
    // edition they name is not the last word: a reissue's barcode and remastered recordings can point at an edition of
    // Apple's that does not move while the one that does carries other codes (Lynyrd Skynyrd's "Pronounced' Leh-'Nerd
    // 'Skin-'Nerd"), so the title is asked then too, with the same artist (or the song's credit) as it always needs; a
    // title that finds nothing leaves the identifiers' still.
    if (!wantsIdentifiers) byTitle(year, persistAnswer);
    else {
        identifierCover(albumURI, album, trackURI, pixels, ^(NSURL *remote, SGMotionIdentifierOutcome outcome) {
            if (ticket.cancelled) return;
            if (generation != sg_generation) { deliver(nil, NO); return; }
            if (outcome != SGMotionIdentifierClip && verifiedClip(albumURI)) { deliver(nil, NO); return; }
            if (SGMotionIdentifierPermitsTitleFallback(outcome)) { byTitle(nil, outcome != SGMotionIdentifierMetadataUnavailable); return; }
            if (outcome != SGMotionIdentifierStill) { deliver(remote, outcome == SGMotionIdentifierClip); return; }
            // A still edition: the title only within the album's year, and not at all without one (inYear).
            albumYear(albumURI, ^(NSNumber *released) {
                if (ticket.cancelled) return;
                if (released && generation == sg_generation) byTitle(released, YES);
                else deliver(@NO, NO);
            });
        });
    }
    return ticket;
}

SGMotionTicket *SGMotionRequestSongCover(NSString *artist, NSString *album, NSString *song, NSString *albumURI, NSString *trackURI, CGFloat pixels, void (^done)(NSURL *)) {
    return requestCover(artist, album, song, albumURI, trackURI, NO, nil, YES, pixels, ^(NSURL *file, BOOL identified) { done(file); });
}

static NSString *pageStillKey(NSString *uri, NSString *artist, NSString *album) {
    return [NSString stringWithFormat:@"page-still\n%@\n%@\n%@\n%@", deviceStorefront(), uri, plain(artist), plain(album)];
}

void SGMotionPageAlbumCover(NSString *artist, NSString *album, NSString *uri, BOOL persist, CGFloat pixels, void (^done)(NSURL *, BOOL identified)) {
    NSString *key = pageStillKey(uri, artist, album);
    NSArray *cached = sg_kept[key];
    requestCover(artist, album, nil, uri, nil, YES, nil, persist, pixels, ^(NSURL *file, BOOL identified) {
        if (!identified) discardAlbumAnswer(key, cached);
        done(file, identified);
    });
}

void SGMotionPageStillEditionCover(NSString *albumURI, NSString *artist, NSString *album, CGFloat pixels, void (^done)(NSURL *)) {
    NSUInteger generation = sg_generation;
    if (verifiedClip(albumURI)) { SGMotionPageAlbumCover(artist, album, albumURI, YES, pixels, ^(NSURL *file, BOOL identified) { done(file); }); return; }
    albumYear(albumURI, ^(NSNumber *year) {
        if (generation != sg_generation || (!year && !verifiedClip(albumURI))) { done(nil); return; }
        requestCover(artist, album, nil, albumURI, nil, YES, year, YES, pixels, ^(NSURL *file, BOOL identified) { done(file); });
    });
}

static NSDictionary *savedPortrait(NSString *uri, NSString *artist, NSString *album) {
    NSDictionary *saved = [sg_kept[pageStillKey(uri, artist, album)] firstObject];
    if (!saved) return nil;
    NSString *upc = upcKey(deviceStorefront(), uri);
    id facts = sg_kept[factsKey(uri)];
    if (sg_kept[upc] || sg_waiting[upc] || (facts && facts != saved[@"facts"])) return nil;
    return saved;
}

NSArray<NSURL *> *SGMotionPageArtwork(NSString *uri, NSString *artist, NSString *album, BOOL showsPortrait, CGFloat pixels) {
    setUp();
    NSArray *(^clips)(id) = ^NSArray *(id address) {
        if (![address isKindOfClass:NSURL.class]) return nil;
        NSDictionary *saved = [sg_kept[pageDetailKey(album, address, pixels)] firstObject];
        if (!saved) return nil;
        NSURL *detail = [NSURL URLWithString:saved[@"url"]];
        return [detail isEqual:address] ? @[address] : @[address, detail];
    };
    NSString *store = deviceStorefront();
    NSString *base = releaseTitleKey(store, coverKey(artist), coverKey(album));
    NSURL *known = verifiedClip(uri) ?: sg_kept[base];
    if ([known isKindOfClass:NSURL.class]) return clips(known);
    NSDictionary *saved = savedPortrait(uri, artist, album);
    NSDictionary *facts = sg_kept[factsKey(uri)] ?: saved[@"facts"];
    id proof = sg_kept[upcKey(store, uri)];
    if ([proof isKindOfClass:NSString.class]) proof = sg_kept[recordingKey(store, uri, proof, album)];
    if (proof && proof != NSNull.null && !isStillAnswer(proof)) return nil;
    if (showsPortrait) {
        NSDictionary *portrait = [sg_kept[pageStillKey(uri, artist, album)] firstObject];
        if (saved || ((isStillAnswer(proof) || proof == NSNull.null) && [portrait[@"facts"] isEqual:facts])) return @[];
    }
    if (!facts) {
        // A disk hint can hold the veil, never authorize an edition before its identifiers resolve.
        NSString *prefix = [base stringByAppendingString:@"\n"];
        for (NSString *key in sg_albumAnswers)
            if ([sg_albumAnswers[key][@"scopeURI"] isEqual:uri] && [key hasPrefix:prefix] && [sg_kept[key] isKindOfClass:NSURL.class]) return clips(sg_kept[key]);
        return nil;
    }
    BOOL restricted = isStillAnswer(proof) || [saved[@"identified"] boolValue];
    if (restricted && ![facts[@"year"] integerValue]) return nil;
    NSString *title = yearKey(base, restricted ? facts[@"year"] : nil);
    return clips(cachedTitle(store, title, title, facts[@"tracks"], NO));
}

void SGMotionPageIdentifierCover(NSString *albumURI, NSString *artist, NSString *album, CGFloat pixels, void (^done)(NSURL *, SGMotionIdentifierOutcome)) {
    NSUInteger generation = sg_generation;
    setUp();
    id known = sg_kept[releaseTitleKey(deviceStorefront(), coverKey(artist), coverKey(album))];
    if (verifiedClip(albumURI) || [known isKindOfClass:NSURL.class]) {
        deliverCoverFile(albumURI, generation, nil, [known isKindOfClass:NSURL.class] ? known : nil, SGMotionIdentifierKnownTitle, done);
        return;
    }
    NSDictionary *saved = savedPortrait(albumURI, artist, album);
    if (saved && SGMotionAppleMusicOn()) {
        if (!sg_kept[factsKey(albumURI)]) keepValue(factsKey(albumURI), saved[@"facts"]);
        done(nil, [saved[@"identified"] boolValue] ? SGMotionIdentifierStill : SGMotionIdentifierMiss);
        return;
    }
    identifierCover(albumURI, album, nil, pixels, ^(NSURL *remote, SGMotionIdentifierOutcome outcome) {
        if (!remote && !verifiedClip(albumURI)) { done(nil, outcome); return; }
        deliverCoverFile(albumURI, generation, nil, remote, outcome, done);
    });
}

#import "Shared/AnimatedArtwork/SGMotionCatalogArtists.inc"

static void pageStillInStorefront(NSString *store, NSString *artist, NSString *album, NSString *uri, SGMotionIdentifierOutcome outcome, CGFloat pixels,
                                  void (^done)(UIImage *, UIColor *)) {
    NSUInteger generation = sg_generation;
    albumRecordsInStorefront(store, artist, album, ^(NSArray *records) {
        if (generation != sg_generation || !records) { done(nil, nil); return; }
        NSMutableArray *matches = [NSMutableArray array];
        NSNumber *tracks = albumFact(uri, @"tracks"), *year = albumFact(uri, @"year");
        for (id record in records) {
            id name = dig(record, @"attributes/name"), credit = dig(record, @"attributes/artistName");
            if (![name isKindOfClass:NSString.class] || ![credit isKindOfClass:NSString.class] ||
                ![plain(name) isEqual:plain(album)] || ![plain(credit) isEqual:plain(artist)]) continue;
            if (tracks.integerValue && ![tracks isEqual:dig(record, @"attributes/trackCount")]) continue;
            if (year.integerValue && ![year isEqual:releaseDateYear(dig(record, @"attributes/releaseDate"))]) continue;
            [matches addObject:record];
        }
        id match = matches.count == 1 ? matches.firstObject : explicitCleanPair(matches, NULL);
        id art = dig(match, @"attributes/editorialArtwork/staticDetailTall");
        NSString *address = artworkAddress(art, pixels);
        NSURL *url = address ? [NSURL URLWithString:address] : nil;
        UIColor *background = detailBackground(art);
        if (!url || !background) {
            if (![store isEqual:@"us"] && (!matches.count || match))
                pageStillInStorefront(@"us", artist, album, uri, outcome, pixels, done);
            else done(nil, nil);
            return;
        }
        NSDictionary *facts = uri ? sg_kept[factsKey(uri)] : nil;
        lookUp([@"album-still\n" stringByAppendingString:url.absoluteString], ^(UIImage *image) {
            if (generation != sg_generation || image.size.height <= image.size.width) { done(nil, nil); return; }
            NSString *key = pageStillKey(uri, artist, album);
            // Only a successful portrait carries release evidence across launches, never a transient title fallback.
            if ((outcome == SGMotionIdentifierStill || outcome == SGMotionIdentifierMiss) && facts && facts == sg_kept[factsKey(uri)] && !verifiedClip(uri)) {
                NSArray *answer = @[@{@"facts":facts, @"identified":outcome == SGMotionIdentifierStill ? @YES : @NO}];
                if (![answer isEqual:sg_kept[key]]) {
                    keepValue(key, answer);
                    keepAlbumAnswer(key, answer, nil);
                }
            }
            done(image, background);
        }, ^(void (^answer)(id, BOOL)) {
            NSMutableURLRequest *request = requestFor(url);
            request.cachePolicy = NSURLRequestReturnCacheDataElseLoad;
            fetch(request, ^id(NSData *data) {
                UIImage *image = [UIImage imageWithData:data];
                return image.size.height > image.size.width ? [image imageByPreparingForDisplay] : nil;
            }, ^(UIImage *value, NSInteger status) { answer(value, value != nil); });
        });
    });
}

void SGMotionPageStill(NSString *artist, NSString *album, NSString *uri, SGMotionIdentifierOutcome outcome, CGFloat pixels,
                       void (^done)(UIImage *, UIColor *)) {
    NSString *key = pageStillKey(uri, artist, album);
    NSArray *cached = sg_kept[key];
    pageStillInStorefront(deviceStorefront(), artist, album, uri, outcome, pixels, ^(UIImage *image, UIColor *color) {
        if (!image) discardAlbumAnswer(key, cached);
        done(image, color);
    });
}

#pragma mark - recordings

// The catalog's songs with this ISRC, for iOS's Music Haptics: the recording itself, not a search by name.
void SGMotionSongsWithISRC(NSString *isrc, void (^done)(NSArray *songs)) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGMotionSongsWithISRC(isrc, done); });
        return;
    }
    if (!isrc.length) {
        done(nil);
        return;
    }
    lookUp([@"isrc\n" stringByAppendingString:isrc], done, ^(void (^answer)(id, BOOL)) {
        // The phone's own country first, as Apple sells some recordings only there; then the US catalog.
        NSString *region = deviceStorefront();
        // filter[isrc] and fields[songs], the brackets escaped: iOS before 17 makes no URL of them bare.
        NSString *(^addressIn)(NSString *) = ^NSString *(NSString *storefront) {
            return [NSString stringWithFormat:@"https://amp-api.music.apple.com/v1/catalog/%@/songs?filter%%5Bisrc%%5D=%@&fields%%5Bsongs%%5D=isrc,durationInMillis,hasHaptics",
                    storefront, escaped(isrc)];
        };
        askCatalog(addressIn(region), @"data", YES, ^(NSArray *found, BOOL answered) {
            if (found.count || [region isEqualToString:@"us"]) {
                answer(found, answered);
                return;
            }
            askCatalog(addressIn(@"us"), @"data", YES, ^(NSArray *inUS, BOOL answeredInUS) { answer(inUS, answeredInUS); });
        });
    });
}

#pragma mark - clearing

void SGMotionCacheBytes(void (^done)(uint64_t bytes)) {
    dispatch_group_t group = dispatch_group_create();
    __block uint64_t total = 0;   // main only
    dispatch_group_enter(group);
    SGMotionStoreBytes(^(uint64_t bytes) { total += bytes; dispatch_group_leave(group); });
    dispatch_group_enter(group);
    NSURL *answers = albumAnswersFile();
    dispatch_async(albumQueue(), ^{
        NSNumber *size = [NSFileManager.defaultManager attributesOfItemAtPath:answers.path error:nil][NSFileSize];
        dispatch_async(dispatch_get_main_queue(), ^{ total += size.unsignedLongLongValue; dispatch_group_leave(group); });
    });
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{ done(total); });
}

void SGMotionCacheClear(void (^done)(BOOL complete)) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGMotionCacheClear(done); });
        return;
    }
    if (!albumAnswersFile()) { done(NO); return; }
    sg_answersCleared = YES;   // a clear before the first lookup: the launch need not read what the clear removes
    setUp();
    sg_generation++;
    [sg_kept removeAllObjects];
    [sg_keptOrder removeAllObjects];
    sg_logoBytes = 0;
    [sg_albumAnswers removeAllObjects];
    [sg_waiting removeAllObjects];
    dispatch_group_t group = dispatch_group_create();
    __block BOOL complete = YES;   // main only
    dispatch_group_enter(group);
    SGMotionStoreClear(^(BOOL clipsGone) { if (!clipsGone) complete = NO; dispatch_group_leave(group); });
    dispatch_group_enter(group);
    NSURL *answers = albumAnswersFile();
    // Behind any write already queued, so an older write cannot bring the file back.
    dispatch_async(albumQueue(), ^{
        NSError *error = nil;
        BOOL gone = [NSFileManager.defaultManager removeItemAtURL:answers error:&error] || ![NSFileManager.defaultManager fileExistsAtPath:answers.path];
        if (!gone) SGLog(@"motion: cannot remove album answers: %@", error.localizedDescription);
        dispatch_async(dispatch_get_main_queue(), ^{ if (!gone) complete = NO; dispatch_group_leave(group); });
    });
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{ done(complete); });
}
