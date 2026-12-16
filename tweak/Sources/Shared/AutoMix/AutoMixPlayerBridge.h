#import <Foundation/Foundation.h>

@interface SGAutoMixPlayerBridge : NSObject
@end

void SGAutoMixPlayerBridgeRegisterPlayer(id player);
id SGAutoMixPlayerBridgeActivePlayer(void);

void SGAutoMixPlayerBridgeFetchQueue(void (^completion)(id currentTrack, NSArray *futureTracks, id queueObject, NSString *revision));
void SGAutoMixPlayerBridgeApplyQueue(NSArray *reorderedFutureTracks, id queueObject, NSString *revision,
                                     void (^completion)(BOOL applied, NSString *reason));
void SGAutoMixPlayerBridgeSkipAndSeek(double targetSeconds, void (^completion)(BOOL ok));
