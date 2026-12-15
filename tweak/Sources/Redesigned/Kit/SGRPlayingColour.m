#import "SGRPlayingColour.h"
#import "SGRBridges.h"
#import "SGRTokens.h"

static UIColor *colour;
static NSString *picture;
static __weak UIImage *sampledImage;
static NSUInteger generation;

static void publish(UIColor *next) {
    if (colour == next || [colour isEqual:next]) return;
    colour = next;
    [NSNotificationCenter.defaultCenter postNotificationName:SGRPlayingColourDidChangeNotification object:nil];
}

static void refresh(void) {
    NSString *owner = nil, *identity = nil;
    UIImage *image = SGRNowPlayingArtwork(&owner, &identity);
    if (![owner isEqual:SGURIString(SGPlayerState().track.URI)]) image = nil;
    if (!image) identity = nil;
    if (sampledImage == image && (picture == identity || [picture isEqual:identity])) return;
    sampledImage = image;
    picture = identity;
    NSUInteger expected = ++generation;
    if (!image) {
        publish(nil);
        return;
    }
    [SGRPalette tintForImage:image surface:SGRElevated(UIColor.blackColor) strong:YES completion:^(UIColor *tint) {
        if (expected == generation) publish(tint);
    }];
}

@interface SGRPlayingColourFollower : NSObject <SGPlayerStateObserver>
@end
@implementation SGRPlayingColourFollower
- (void)playerStateDidChange:(SPTPlayerState *)state { refresh(); }
@end

@implementation SGRPalette (PlayingColour)
+ (UIColor *)playingColour {
    static SGRPlayingColourFollower *follower;
    if (!follower) {
        follower = [SGRPlayingColourFollower new];
        SGAddPlayerStateObserver(follower);
        [NSNotificationCenter.defaultCenter addObserverForName:SGRNowPlayingArtworkDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            refresh();
        }];
        refresh();
    }
    return colour;
}
@end
