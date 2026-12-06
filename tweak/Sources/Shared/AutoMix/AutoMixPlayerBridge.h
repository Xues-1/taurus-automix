#import <Foundation/Foundation.h>

@interface SGAutoMixPlayerBridge : NSObject
@end

void SGAutoMixPlayerBridgeRegisterPlayer(id player);
id SGAutoMixPlayerBridgeActivePlayer(void);

// Fetches the current track, upcoming future tracks, raw queue object (if available), and revision.
// Completion is always invoked on the main queue.
void SGAutoMixPlayerBridgeFetchQueue(void (^completion)(id currentTrack, NSArray *futureTracks, id queueObject, NSString *revision));

// Non-destructively reorders only the active upcoming playback queue (never mutates saved playlists/albums).
// Completion is always invoked on the main queue.
void SGAutoMixPlayerBridgeApplyQueue(NSArray *reorderedFutureTracks, id queueObject, NSString *revision,
                                     void (^completion)(BOOL applied, NSString *reason));
