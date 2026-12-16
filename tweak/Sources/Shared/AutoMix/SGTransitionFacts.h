#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SGTransitionKind) {
    SGTransitionKindNone = 0,
    SGTransitionKindCrossfade,
    SGTransitionKindSpotifyAutomix,
    SGTransitionKindEchoOut,
    SGTransitionKindDualDeck,
};

@interface SGTransitionFacts : NSObject
@property (nonatomic, copy, readonly) NSString *fromURI;
@property (nonatomic, copy, readonly, nullable) NSString *fromUID;
@property (nonatomic, copy, readonly) NSString *toURI;
@property (nonatomic, copy, readonly, nullable) NSString *toUID;
@property (nonatomic, readonly) SGTransitionKind kind;
@property (nonatomic, readonly) BOOL timesKnown;
@property (nonatomic, readonly) NSTimeInterval outStart;
@property (nonatomic, readonly) NSTimeInterval outEnd;
@property (nonatomic, readonly) NSTimeInterval inStart;
@property (nonatomic, readonly) NSTimeInterval inEnd;
@end

FOUNDATION_EXPORT SGTransitionFacts * _Nullable SGAutoMixCurrentTransition(void);
FOUNDATION_EXPORT NSNotificationName const SGAutoMixTransitionDidChangeNotification;
FOUNDATION_EXPORT void SGAutoMixUpdateTransitionFacts(id _Nullable state, SGTransitionKind kind, BOOL timesKnown,
                                                      double outStart, double outEnd, double inStart, double inEnd);

NS_ASSUME_NONNULL_END
