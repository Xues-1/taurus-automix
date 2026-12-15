#import "BulkTracks.h"
#import "Shared/SpotifyMetadata/SGSpotifyAlbumIdentity.h"

static const NSUInteger kMaxPages = 1000, kMaxEntries = 50000;

NSURL *SGRBulkSpotifyURL(NSString *path) {
    if (![path isKindOfClass:NSString.class] || !path.length || path.length > 8192) return nil;
    // Spotify's Mercury addresses are spclient paths, never hosts to send credentials to.
    if ([path hasPrefix:@"hm://"]) {
        if ([path rangeOfString:@"^hm://[a-zA-Z0-9-]+/" options:NSRegularExpressionSearch].location == NSNotFound) return nil;
        path = [path substringFromIndex:@"hm:/".length];
    }
    if ([path hasPrefix:@"/"] && ![path hasPrefix:@"//"]) path = [@"https://spclient.wg.spotify.com" stringByAppendingString:path];
    NSURLComponents *parts = [NSURLComponents componentsWithString:path];
    if (![parts.scheme isEqual:@"https"] || ![parts.host isEqual:@"spclient.wg.spotify.com"] ||
        parts.user || parts.password || parts.port || parts.fragment || !parts.path.length ||
        [parts.path hasPrefix:@"//"] || [parts.path.pathComponents containsObject:@".."]) return nil;
    return parts.URL;
}

static NSString *name(id raw) {
    if ([raw isKindOfClass:NSArray.class]) raw = [raw firstObject];
    if ([raw isKindOfClass:NSDictionary.class]) raw = raw[@"name"];
    return [raw isKindOfClass:NSString.class] && [raw length] && [raw length] <= 1024 ? raw : nil;
}

@implementation SGRBulkTrack
- (void)addMetadata:(NSDictionary *)metadata {
    if (![metadata isKindOfClass:NSDictionary.class]) return;
    if (!_title) self.title = name(metadata[@"title"]) ?: name(metadata[@"name"]);
    if (!_artist) self.artist = name(metadata[@"artist_name"]) ?: name(metadata[@"artist"]) ?: name(metadata[@"artists"]);
    if (!_album) self.album = name(metadata[@"album_title"]) ?: name(metadata[@"album"]);
    id duration = metadata[@"duration_ms"] ?: metadata[@"duration"];
    if (!_seconds && [duration respondsToSelector:@selector(integerValue)] && [duration integerValue] > 0)
        _seconds = [duration integerValue] / 1000;
}
@end

@implementation SGRBulkTracks {
    NSString *_uri;
    NSMutableArray<SGRBulkTrack *> *_ordered;
    NSMutableDictionary<NSString *, SGRBulkTrack *> *_byID;
    NSMutableSet<NSURL *> *_visited;
    NSMutableArray *_pending;
    NSUInteger _entries;
}
- (instancetype)initWithURI:(NSString *)uri {
    if (!(self = [super init])) return nil;
    if (!SGSpotifyValidURI(uri, @"album") && !SGSpotifyValidURI(uri, @"playlist")) return nil;
    _uri = [uri copy];
    _ordered = [NSMutableArray array];
    _byID = [NSMutableDictionary dictionary];
    _pending = [NSMutableArray array];
    _nextURL = SGRBulkSpotifyURL([@"/context-resolve/v1/" stringByAppendingString:uri]);
    _visited = [NSMutableSet setWithObject:_nextURL];
    return self;
}
- (NSArray *)tracks { return _ordered; }
- (BOOL)append:(id)entry {
    if (![entry isKindOfClass:NSDictionary.class] || ++_entries > kMaxEntries) return NO;
    id metadata = entry[@"metadata"];
    if (metadata && ![metadata isKindOfClass:NSDictionary.class]) return NO;
    if ([entry[@"is_local"] isEqual:@YES] || [metadata[@"is_local"] isEqual:@"true"] || [metadata[@"is_local"] isEqual:@YES]) return YES;
    NSString *uri = entry[@"uri"];
    if (!uri) uri = SGSpotifyTrackURIFromGID(entry[@"gid"]);
    if (![uri isKindOfClass:NSString.class]) return NO;
    if (!SGSpotifyValidURI(uri, @"track")) return YES;
    NSString *trackID = [uri substringFromIndex:@"spotify:track:".length];
    SGRBulkTrack *track = _byID[trackID];
    if (!track) {
        track = [SGRBulkTrack new];
        track.trackID = trackID;
        _byID[trackID] = track;
        [_ordered addObject:track];
    }
    [track addMetadata:metadata];
    [track addMetadata:entry];
    return YES;
}
- (BOOL)consume:(id)response {
    if (!_nextURL || ![response isKindOfClass:NSDictionary.class]) return NO;
    BOOL first = _visited.count == 1;
    if ((first || response[@"uri"]) && ![response[@"uri"] isEqual:_uri]) return NO;
    NSArray *pages = response[@"pages"];
    if (!pages && !first) pages = @[response];
    if (![pages isKindOfClass:NSArray.class] || pages.count + _pending.count > kMaxPages - _pageCount) return NO;
    _nextURL = nil;
    id next = response[@"pages"] ? response[@"next_page_url"] : nil;
    if (next && next != NSNull.null && ![next isEqual:@""]) {
        if (![next isKindOfClass:NSString.class]) return NO;
        [_pending addObject:next];
    }
    for (id page in pages.reverseObjectEnumerator) {
        if (![page isKindOfClass:NSDictionary.class]) return NO;
        [_pending addObject:page];
    }
    while (_pending.count) {
        id page = _pending.lastObject;
        [_pending removeLastObject];
        if (_pageCount >= kMaxPages) return NO;
        if ([page isKindOfClass:NSString.class]) {
            _nextURL = SGRBulkSpotifyURL(page);
            if (!_nextURL || [_visited containsObject:_nextURL] || _visited.count >= kMaxPages) return NO;
            [_visited addObject:_nextURL];
            return YES;
        }
        NSArray *tracks = page[@"tracks"];
        if (tracks && ![tracks isKindOfClass:NSArray.class]) return NO;
        if (!tracks.count && [page[@"page_url"] isKindOfClass:NSString.class] && [page[@"page_url"] length]) {
            NSURL *url = SGRBulkSpotifyURL(page[@"page_url"]);
            if (!url) return NO;
            if (![_visited containsObject:url]) {
                [_pending addObject:page[@"page_url"]];
                continue;
            }
        }
        if (!tracks) return NO;
        _pageCount++;
        for (id entry in tracks) if (![self append:entry]) return NO;
        id cursor = page[@"next_page_url"];
        if (cursor && cursor != NSNull.null && ![cursor isEqual:@""]) {
            if (![cursor isKindOfClass:NSString.class]) return NO;
            id following = _pending.lastObject;
            if (![following isKindOfClass:NSDictionary.class] || ![following[@"page_url"] isEqual:cursor])
                [_pending addObject:cursor];
        }
    }
    return YES;
}
@end
