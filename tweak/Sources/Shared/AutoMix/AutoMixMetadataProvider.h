#import <Foundation/Foundation.h>

@interface SGAutoMixTrackFeatures : NSObject
@property (nonatomic, copy) NSString *uri;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artistURI;
@property (nonatomic, copy) NSString *provider;
@property (nonatomic) BOOL hasServerPlan;
@property (nonatomic, copy) NSString *transitionTargetURI;
@property (nonatomic) double fadeOutTempoBPM;
@property (nonatomic) double fadeInTempoBPM;
@property (nonatomic) double mixability;
@property (nonatomic) NSInteger musicalKey;
@property (nonatomic) double energy;
@end

SGAutoMixTrackFeatures *SGAutoMixFeaturesForTrack(id track);
double SGAutoMixPairCompatibilityScore(SGAutoMixTrackFeatures *from, SGAutoMixTrackFeatures *to, BOOL *outHasSignal);
