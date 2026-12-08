// What the redesigned screens read from Spotify and ask of it, through one hook each, so no screen
// hooks the player a second time.
//
// Player state is Shared/Player/PlayerState.h's, imported here so a redesigned screen needs one header.
//
// A wanted track and source own the outstanding request. The displayed picture keeps its own
// track and album until a verified delivery replaces it or its chosen revision is withdrawn.
// For native view reads only a matching Spotify image digest establishes ownership, not timing.
//
// Threading: everything here is main thread only; the player's reports are moved onto it.
#import <UIKit/UIKit.h>
#import "Headers/SPTPlayer.h"
#import "Shared/Player/PlayerState.h"

#pragma mark - now playing artwork

typedef NS_ENUM(NSInteger, SGRArtworkQuality) {
    SGRArtworkQualityLow,     // the now playing bar's 40pt cover
    SGRArtworkQualityHigh,    // the player's own cover
    SGRArtworkQualityExact,   // the picture the track's metadata names, fetched by the Kit
};
// Read SGRNowPlayingArtwork on notification and attachment. Nil means no displayed artwork.
extern NSNotificationName const SGRNowPlayingArtworkDidChangeNotification;
// A view read passes nil and must match a wanted Spotify digest. Only a delivery explicitly
// requested for a track may pass its captured URI as evidence for a metadata-less source.
void SGRSetNowPlayingArtwork(UIImage *image, NSString *trackURI, SGRArtworkQuality quality);
// The last artwork published; `trackURI` and `identity` (for -[SGRArtworkField setArtwork:identity:
// animated:]: the same identity is the same picture) are filled when asked for. Until the playing
// track's own picture is in, this is the last one unless its owning album's choice was removed or replaced.
UIImage *SGRNowPlayingArtwork(NSString **trackURI, NSString **identity);

#pragma mark - the player's open and close

// While the full screen player opens or closes (Shared/Player/PlayerEvents.x announces it).
BOOL SGRPlayerIsTransitioning(void);
// Calls `changed` for SGPlayerTransitionNotification and SGPlayerTransitionEndedNotification for as long
// as `owner` lives. The block is handed the owner so it need not capture it.
void SGRObservePlayerTransition(id owner, void (^changed)(id owner));
