#import "Shared/SpotifyMetadata/SGSpotifyAlbumIdentity.h"
#import "SongMenuURI.h"

#define SGKeySongMenuAlbum @"spotifyglass.songMenu.album"

static inline NSString *SGSongMenuText(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *text = [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return text.length ? text : nil;
}

static inline NSString *SGSongMenuSubtitle(NSString *artist, NSString *album) {
    artist = SGSongMenuText(artist);
    album = SGSongMenuText(album);
    if (!artist || !album) return nil;
    NSString *suffix = [@" • " stringByAppendingString:album];
    return [artist hasSuffix:suffix] ? artist : [artist stringByAppendingString:suffix];
}

static inline BOOL SGSongMenuTrack(NSString *uri) {
    uri = SGSongMenuCanonicalURI(uri);
    return SGSpotifyValidURI(uri, @"track") ||
        ([uri hasPrefix:@"spotify:local:"] && [uri componentsSeparatedByString:@":"].count == 6);
}
