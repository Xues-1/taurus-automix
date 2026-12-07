#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, SGAutoMixPreflightStatus) {
    SGAutoMixPreflightReady = 0,
    SGAutoMixPreflightInsufficientTracks,
    SGAutoMixPreflightLowMixability,
    SGAutoMixPreflightUnavailable
};

@interface SGAutoMixEngineResult : NSObject
@property (nonatomic) SGAutoMixPreflightStatus status;
@property (nonatomic, copy) NSArray *reorderedTracks;
@property (nonatomic) NSUInteger eligibleCount;
@property (nonatomic) double baselineMixableRatio;
@property (nonatomic) double optimizedMixableRatio;
@property (nonatomic) BOOL hasAcousticSignals;
@property (nonatomic) BOOL orderChanged;
@property (nonatomic) NSUInteger resolvedBPMCount;
@property (nonatomic, copy) NSString *shortSummary;
@property (nonatomic, copy) NSString *sourceBreakdown;
@property (nonatomic, copy) NSString *summary;
@property (nonatomic, copy) NSString *userMessage;
@end

// Computes an optimal non-destructive active queue order on a background serial queue.
// Completion is always invoked on the main queue.
void SGAutoMixEngineComputeOrder(id currentTrack, NSArray *futureTracks, BOOL preserveHandQueue,
                                 void (^completion)(SGAutoMixEngineResult *result));
