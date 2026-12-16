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
@property (nonatomic) BOOL orderChanged;
@property (nonatomic) BOOL hasAcousticSignals;
@property (nonatomic) NSUInteger totalTracksEvaluated;
@property (nonatomic) double baselineMixableRatio;
@property (nonatomic) double optimizedMixableRatio;
@property (nonatomic) double averagePairScore;
@property (nonatomic, copy) NSString *summary;
@property (nonatomic, copy) NSString *shortSummary;
@property (nonatomic, copy) NSString *sourceBreakdown;
@end

void SGAutoMixEngineComputeOrder(id currentTrack, NSArray *futureTracks, BOOL preserveHandQueue,
                                 void (^completion)(SGAutoMixEngineResult *result));
