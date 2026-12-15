#import "Core/SGCore.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/SpotifyMetadata/SGSpotifyMetadata.h"
#import "SGRLibrarySongIndex.h"

NSNotificationName const SGRLibrarySongIndexDidUpdateNotification = @"spotifyglass.library.songIndexDidUpdate";

static const NSUInteger kMaxSavedTracks = 5000;
static const NSTimeInterval kRefreshIntervalSeconds = 300.0;
static const NSTimeInterval kSearchDebounceSeconds = 0.040;

static NSString *foldText(NSString *text) {
    if (!text.length) return @"";
    return [text stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch locale:nil];
}

@implementation SGRLibraryTrack
- (void)computeFolded {
    _titleFolded = foldText(_title);
    _artistFolded = foldText(_artist);
    _albumFolded = foldText(_album);
}

- (NSDictionary *)toDictionary {
    return @{
        @"id": _trackID ?: @"",
        @"uri": _uri ?: @"",
        @"t": _title ?: @"",
        @"a": _artist ?: @"",
        @"au": _artistURI ?: @"",
        @"al": _album ?: @"",
        @"alu": _albumURI ?: @"",
        @"y": _year ?: @"",
        @"art": _artworkURL ?: @"",
        @"ex": @(_explicitTrack),
        @"at": @(_addedAt),
    };
}

+ (instancetype)fromDictionary:(NSDictionary *)d {
    if (![d isKindOfClass:NSDictionary.class]) return nil;
    NSString *uri = [d[@"uri"] isKindOfClass:NSString.class] ? d[@"uri"] : nil;
    NSString *title = [d[@"t"] isKindOfClass:NSString.class] ? d[@"t"] : nil;
    if (!uri.length || !title.length) return nil;
    SGRLibraryTrack *t = [SGRLibraryTrack new];
    t.trackID = [d[@"id"] isKindOfClass:NSString.class] ? d[@"id"] : @"";
    t.uri = uri;
    t.title = title;
    t.artist = [d[@"a"] isKindOfClass:NSString.class] ? d[@"a"] : @"";
    t.artistURI = [d[@"au"] isKindOfClass:NSString.class] ? d[@"au"] : @"";
    t.album = [d[@"al"] isKindOfClass:NSString.class] ? d[@"al"] : @"";
    t.albumURI = [d[@"alu"] isKindOfClass:NSString.class] ? d[@"alu"] : @"";
    t.year = [d[@"y"] isKindOfClass:NSString.class] ? d[@"y"] : @"";
    t.artworkURL = [d[@"art"] isKindOfClass:NSString.class] ? d[@"art"] : @"";
    t.explicitTrack = [d[@"ex"] boolValue];
    t.addedAt = [d[@"at"] doubleValue];
    [t computeFolded];
    return t;
}
@end

@implementation SGRLibrarySongIndex {
    dispatch_queue_t _queue;
    NSArray<SGRLibraryTrack *> *_tracks;
    NSInteger _totalCount;
    NSString *_topTrackID;
    NSTimeInterval _lastRefreshAt;
    BOOL _loadedCache;
    BOOL _refreshing;
    dispatch_block_t _pendingSearch;
    NSUInteger _searchGen;
}

+ (instancetype)shared {
    static SGRLibrarySongIndex *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ instance = [SGRLibrarySongIndex new]; });
    return instance;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0);
    _queue = dispatch_queue_create("com.taurus.library-search.index", attr);
    _tracks = @[];
    return self;
}

- (NSURL *)cacheURL {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"com.taurus.library-songs-v1.json"];
}

- (void)loadCacheLocked {
    if (_loadedCache) return;
    _loadedCache = YES;
    NSURL *url = [self cacheURL];
    if (!url) return;
    NSData *data = [NSData dataWithContentsOfURL:url];
    if (!data.length) return;
    NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![root isKindOfClass:NSDictionary.class]) return;
    NSArray *rawTracks = [root[@"tracks"] isKindOfClass:NSArray.class] ? root[@"tracks"] : nil;
    NSMutableArray<SGRLibraryTrack *> *parsed = [NSMutableArray arrayWithCapacity:rawTracks.count];
    for (id item in rawTracks) {
        SGRLibraryTrack *t = [SGRLibraryTrack fromDictionary:item];
        if (t) [parsed addObject:t];
    }
    _tracks = [parsed copy];
    _totalCount = [root[@"total"] integerValue];
    _topTrackID = [root[@"topTrackID"] isKindOfClass:NSString.class] ? root[@"topTrackID"] : nil;
    _lastRefreshAt = [root[@"updatedAt"] doubleValue];
}

- (void)saveCacheLocked {
    NSURL *url = [self cacheURL];
    if (!url) return;
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:_tracks.count];
    for (SGRLibraryTrack *t in _tracks) [arr addObject:[t toDictionary]];
    NSDictionary *root = @{
        @"version": @1,
        @"total": @(_totalCount),
        @"topTrackID": _topTrackID ?: @"",
        @"updatedAt": @(_lastRefreshAt),
        @"tracks": arr,
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:root options:0 error:nil];
    if (data) [data writeToURL:url atomically:YES];
}

- (void)warmAndRefreshIfNeeded {
    dispatch_async(_queue, ^{
        [self loadCacheLocked];
        NSTimeInterval now = NSDate.date.timeIntervalSince1970;
        if (self->_refreshing) return;
        if (self->_tracks.count > 0 && (now - self->_lastRefreshAt) < kRefreshIntervalSeconds) return;
        [self beginRefreshLocked];
    });
}

- (void)withAuthToken:(void (^)(NSString *bearer))done {
    NSString *auth = SGKaraokeSpotifyAuthorization();
    if (auth.length) {
        done(auth);
        return;
    }
    SGSpclientHeaders(^(NSDictionary<NSString *, NSString *> *headers) {
        NSString *h = headers[@"Authorization"] ?: headers[@"authorization"];
        done(h);
    });
}

- (void)beginRefreshLocked {
    _refreshing = YES;
    [self withAuthToken:^(NSString *bearer) {
        if (!bearer.length) {
            dispatch_async(self->_queue, ^{ self->_refreshing = NO; });
            return;
        }
        [self fetchMeTracksOffset:0 limit:1 bearer:bearer accumulated:nil deltaCheck:YES];
    }];
}

- (SGRLibraryTrack *)trackFromWebAPIItem:(NSDictionary *)item indexFallback:(NSTimeInterval)fallbackTime {
    if (![item isKindOfClass:NSDictionary.class]) return nil;
    NSDictionary *tr = [item[@"track"] isKindOfClass:NSDictionary.class] ? item[@"track"] : item;
    NSString *uri = [tr[@"uri"] isKindOfClass:NSString.class] ? tr[@"uri"] : nil;
    NSString *name = [tr[@"name"] isKindOfClass:NSString.class] ? tr[@"name"] : nil;
    if (!uri.length || !name.length) return nil;
    SGRLibraryTrack *t = [SGRLibraryTrack new];
    t.trackID = [tr[@"id"] isKindOfClass:NSString.class] ? tr[@"id"] : @"";
    t.uri = uri;
    t.title = name;
    t.explicitTrack = [tr[@"explicit"] boolValue];

    NSArray *artists = [tr[@"artists"] isKindOfClass:NSArray.class] ? tr[@"artists"] : nil;
    NSMutableArray<NSString *> *artistNames = [NSMutableArray array];
    for (NSDictionary *a in artists) {
        if ([a isKindOfClass:NSDictionary.class] && [a[@"name"] isKindOfClass:NSString.class]) {
            [artistNames addObject:a[@"name"]];
            if (!t.artistURI.length && [a[@"uri"] isKindOfClass:NSString.class]) t.artistURI = a[@"uri"];
        }
    }
    t.artist = [artistNames componentsJoinedByString:@", "];

    NSDictionary *album = [tr[@"album"] isKindOfClass:NSDictionary.class] ? tr[@"album"] : nil;
    t.album = [album[@"name"] isKindOfClass:NSString.class] ? album[@"name"] : @"";
    t.albumURI = [album[@"uri"] isKindOfClass:NSString.class] ? album[@"uri"] : @"";
    NSString *rel = [album[@"release_date"] isKindOfClass:NSString.class] ? album[@"release_date"] : @"";
    t.year = rel.length >= 4 ? [rel substringToIndex:4] : @"";

    NSArray *images = [album[@"images"] isKindOfClass:NSArray.class] ? album[@"images"] : nil;
    if (images.count) {
        NSDictionary *best = images.count >= 2 ? images[1] : images.firstObject;
        if ([best isKindOfClass:NSDictionary.class] && [best[@"url"] isKindOfClass:NSString.class]) {
            t.artworkURL = best[@"url"];
        }
    }
    t.addedAt = fallbackTime;
    [t computeFolded];
    return t;
}

- (void)fetchMeTracksOffset:(NSUInteger)offset
                      limit:(NSUInteger)limit
                     bearer:(NSString *)bearer
                accumulated:(NSMutableArray<SGRLibraryTrack *> *)accumulated
                 deltaCheck:(BOOL)deltaCheck {
    NSString *urlStr = [NSString stringWithFormat:@"https://api.spotify.com/v1/me/tracks?limit=%lu&offset=%lu",
                        (unsigned long)limit, (unsigned long)offset];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
    req.timeoutInterval = 15;
    [req setValue:bearer forHTTPHeaderField:@"Authorization"];
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSHTTPURLResponse *http = [resp isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)resp : nil;
        if (http.statusCode == 401 || http.statusCode == 403) {
            [self fallbackToSpclientContextResolve];
            return;
        }
        if (http.statusCode == 429) {
            NSString *ra = http.allHeaderFields[@"Retry-After"];
            NSTimeInterval wait = MAX(1.0, MIN(10.0, ra.doubleValue));
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), self->_queue, ^{
                [self fetchMeTracksOffset:offset limit:limit bearer:bearer accumulated:accumulated deltaCheck:deltaCheck];
            });
            return;
        }
        if (err || http.statusCode < 200 || http.statusCode >= 300 || !data.length) {
            dispatch_async(self->_queue, ^{ self->_refreshing = NO; });
            return;
        }
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![json isKindOfClass:NSDictionary.class]) {
            dispatch_async(self->_queue, ^{ self->_refreshing = NO; });
            return;
        }
        NSInteger total = [json[@"total"] integerValue];
        NSArray *items = [json[@"items"] isKindOfClass:NSArray.class] ? json[@"items"] : @[];
        if (deltaCheck) {
            NSDictionary *firstItem = items.firstObject;
            NSDictionary *firstTrack = [firstItem isKindOfClass:NSDictionary.class] ? firstItem[@"track"] : nil;
            NSString *topID = [firstTrack[@"id"] isKindOfClass:NSString.class] ? firstTrack[@"id"] : @"";
            dispatch_async(self->_queue, ^{
                if (self->_tracks.count > 0 && self->_totalCount == total && [self->_topTrackID isEqualToString:topID]) {
                    self->_lastRefreshAt = NSDate.date.timeIntervalSince1970;
                    self->_refreshing = NO;
                    [self saveCacheLocked];
                    return;
                }
                NSMutableArray<SGRLibraryTrack *> *acc = [NSMutableArray arrayWithCapacity:(NSUInteger)MIN(total, (NSInteger)kMaxSavedTracks)];
                [self fetchMeTracksOffset:0 limit:50 bearer:bearer accumulated:acc deltaCheck:NO];
            });
            return;
        }

        NSMutableArray<SGRLibraryTrack *> *acc = accumulated ?: [NSMutableArray array];
        NSTimeInterval baseTime = NSDate.date.timeIntervalSince1970;
        for (NSUInteger i = 0; i < items.count; i++) {
            SGRLibraryTrack *t = [self trackFromWebAPIItem:items[i] indexFallback:baseTime - (double)(offset + i)];
            if (t) [acc addObject:t];
        }
        BOOL hasMore = [json[@"next"] isKindOfClass:NSString.class] && [json[@"next"] length] > 0;
        if (hasMore && acc.count < kMaxSavedTracks && items.count > 0) {
            [self fetchMeTracksOffset:offset + items.count limit:50 bearer:bearer accumulated:acc deltaCheck:NO];
            return;
        }
        dispatch_async(self->_queue, ^{
            self->_tracks = [acc copy];
            self->_totalCount = total > 0 ? total : (NSInteger)acc.count;
            self->_topTrackID = acc.firstObject.trackID ?: @"";
            self->_lastRefreshAt = NSDate.date.timeIntervalSince1970;
            self->_refreshing = NO;
            [self saveCacheLocked];
            dispatch_async(dispatch_get_main_queue(), ^{
                [NSNotificationCenter.defaultCenter postNotificationName:SGRLibrarySongIndexDidUpdateNotification object:nil];
            });
        });
    }] resume];
}

- (void)fallbackToSpclientContextResolve {
    SGSpotifyMetadataRequest(@"/context-resolve/v1/spotify:collection:tracks", nil, ^(NSData *data, NSInteger status, NSError *error) {
        if (error || status < 200 || status >= 300 || !data.length) {
            dispatch_async(self->_queue, ^{ self->_refreshing = NO; });
            return;
        }
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        NSArray *pages = [json[@"pages"] isKindOfClass:NSArray.class] ? json[@"pages"] : @[];
        NSMutableArray<SGRLibraryTrack *> *acc = [NSMutableArray array];
        NSTimeInterval baseTime = NSDate.date.timeIntervalSince1970;
        for (NSDictionary *page in pages) {
            NSArray *tracks = [page isKindOfClass:NSDictionary.class] && [page[@"tracks"] isKindOfClass:NSArray.class] ? page[@"tracks"] : @[];
            for (NSDictionary *entry in tracks) {
                if (![entry isKindOfClass:NSDictionary.class]) continue;
                NSDictionary *meta = [entry[@"metadata"] isKindOfClass:NSDictionary.class] ? entry[@"metadata"] : @{};
                NSString *uri = [entry[@"uri"] isKindOfClass:NSString.class] ? entry[@"uri"] : nil;
                NSString *title = [meta[@"title"] isKindOfClass:NSString.class] ? meta[@"title"] : nil;
                if (!uri.length || !title.length) continue;
                SGRLibraryTrack *t = [SGRLibraryTrack new];
                t.uri = uri;
                t.trackID = [uri hasPrefix:@"spotify:track:"] ? [uri substringFromIndex:@"spotify:track:".length] : @"";
                t.title = title;
                t.artist = [meta[@"artist_name"] isKindOfClass:NSString.class] ? meta[@"artist_name"] : @"";
                t.artistURI = [meta[@"artist_uri"] isKindOfClass:NSString.class] ? meta[@"artist_uri"] : @"";
                t.album = [meta[@"album_title"] isKindOfClass:NSString.class] ? meta[@"album_title"] : @"";
                t.albumURI = [meta[@"album_uri"] isKindOfClass:NSString.class] ? meta[@"album_uri"] : @"";
                t.year = [meta[@"year"] isKindOfClass:NSString.class] ? meta[@"year"] : @"";
                NSString *img = [meta[@"image_url"] isKindOfClass:NSString.class] ? meta[@"image_url"] : @"";
                if ([img hasPrefix:@"spotify:image:"]) {
                    img = [@"https://i.scdn.co/image/" stringByAppendingString:[img substringFromIndex:@"spotify:image:".length]];
                }
                t.artworkURL = img;
                t.explicitTrack = [meta[@"explicit"] isEqual:@"true"] || [meta[@"explicit"] isEqual:@YES];
                t.addedAt = baseTime - (double)acc.count;
                [t computeFolded];
                [acc addObject:t];
                if (acc.count >= kMaxSavedTracks) break;
            }
            if (acc.count >= kMaxSavedTracks) break;
        }
        dispatch_async(self->_queue, ^{
            if (acc.count > 0) {
                self->_tracks = [acc copy];
                self->_totalCount = (NSInteger)acc.count;
                self->_topTrackID = acc.firstObject.trackID ?: @"";
                self->_lastRefreshAt = NSDate.date.timeIntervalSince1970;
                [self saveCacheLocked];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [NSNotificationCenter.defaultCenter postNotificationName:SGRLibrarySongIndexDidUpdateNotification object:nil];
                });
            }
            self->_refreshing = NO;
        });
    });
}

- (void)searchQuery:(NSString *)query completion:(void (^)(NSArray<SGRLibraryTrack *> *matches))completion {
    if (!completion) return;
    NSString *trimmed = [query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    if (!trimmed.length) {
        dispatch_async(_queue, ^{
            if (self->_pendingSearch) dispatch_block_cancel(self->_pendingSearch);
            self->_pendingSearch = nil;
            self->_searchGen++;
            dispatch_async(dispatch_get_main_queue(), ^{ completion(@[]); });
        });
        return;
    }
    dispatch_async(_queue, ^{
        [self loadCacheLocked];
        if (self->_pendingSearch) dispatch_block_cancel(self->_pendingSearch);
        NSUInteger gen = ++self->_searchGen;
        __weak typeof(self) weakSelf = self;
        dispatch_block_t work = dispatch_block_create(0, ^{
            typeof(self) me = weakSelf;
            if (!me || gen != me->_searchGen) return;
            NSArray<SGRLibraryTrack *> *results = [me executeSearchLocked:trimmed];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (gen == me->_searchGen) completion(results);
            });
        });
        self->_pendingSearch = work;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSearchDebounceSeconds * NSEC_PER_SEC)), self->_queue, work);
    });
}

- (NSArray<SGRLibraryTrack *> *)executeSearchLocked:(NSString *)query {
    NSString *folded = foldText(query);
    NSArray<NSString *> *rawTokens = [folded componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    for (NSString *tok in rawTokens) if (tok.length) [tokens addObject:tok];
    if (!tokens.count || !_tracks.count) return @[];

    NSMutableArray<NSDictionary *> *scored = [NSMutableArray array];
    for (SGRLibraryTrack *t in _tracks) {
        BOOL allMatch = YES;
        double score = 0.0;
        for (NSString *tok in tokens) {
            BOOL inTitle = [t.titleFolded containsString:tok];
            BOOL inArtist = [t.artistFolded containsString:tok];
            BOOL inAlbum = [t.albumFolded containsString:tok];
            if (!inTitle && !inArtist && !inAlbum) {
                allMatch = NO;
                break;
            }
            if (inTitle) {
                if ([t.titleFolded isEqualToString:folded]) score += 4.0;
                else if ([t.titleFolded hasPrefix:tok]) score += 3.0;
                else score += 2.0;
            } else if (inArtist) {
                score += 1.5;
            } else {
                score += 1.0;
            }
        }
        if (allMatch) [scored addObject:@{@"s": @(score), @"t": t}];
    }
    [scored sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        double sa = [a[@"s"] doubleValue], sb = [b[@"s"] doubleValue];
        if (sa != sb) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
        SGRLibraryTrack *ta = a[@"t"], *tb = b[@"t"];
        if (ta.addedAt != tb.addedAt) return ta.addedAt > tb.addedAt ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSMutableArray<SGRLibraryTrack *> *out = [NSMutableArray arrayWithCapacity:scored.count];
    for (NSDictionary *entry in scored) [out addObject:entry[@"t"]];
    return [out copy];
}

@end
