#import "SongMenuAlbum.h"
#import "SongMenu.h"
#import "Shared/SpotifyMetadata/SGSpotifyTrack.h"

@implementation SGSongMenuAlbum {
    dispatch_block_t _cancel;
    NSUInteger _generation;
}

- (void)dealloc {
    [self cancel];
}

- (void)cancel {
    ++_generation;
    if (_cancel) _cancel();
    _cancel = nil;
}

- (void)load:(NSString *)uri completion:(void (^)(NSString *album))completion {
    [self cancel];
    uri = SGSongMenuCanonicalURI(uri);
    if (!SGSpotifyValidURI(uri, @"track")) return;
    static NSCache<NSString *, NSString *> *albums;
    if (!albums) {
        albums = [NSCache new];
        albums.countLimit = 128;
    }
    NSString *cached = [albums objectForKey:uri];
    if (cached) {
        completion(cached);
        return;
    }
    NSUInteger generation = _generation;
    __weak SGSongMenuAlbum *weak = self;
    NSData *body = SGSpotifyExtensionRequest(@[uri], @[@(SGSpotifyTrackV4)]);
    _cancel = SGSpotifyMetadataRequest(SGSpotifyExtendedMetadataPath, body, ^(NSData *data, NSInteger status, NSError *error) {
        enum { kTrackAlbum = 3, kAlbumName = 2 };
        NSArray *track = !error && status == 200 ? SGSpotifyTrackInReply(data, uri) : nil;
        NSString *name = SGSongMenuText(SGPBText(SGPBFirst(SGTrackMessage(track, kTrackAlbum), kAlbumName)));
        dispatch_async(dispatch_get_main_queue(), ^{
            SGSongMenuAlbum *live = weak;
            if (!live || generation != live->_generation) return;
            live->_cancel = nil;
            if (name) {
                [albums setObject:name forKey:uri];
                completion(name);
            }
        });
    });
}
@end
