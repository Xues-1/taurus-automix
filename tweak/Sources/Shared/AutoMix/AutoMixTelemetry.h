#import <Foundation/Foundation.h>
#import "AutoMixQueueEngine.h"

void SGAutoMixTelemetrySetShuffling(BOOL active);
void SGAutoMixTelemetryRecordTransition(BOOL usedServerPlan, BOOL usedLocalDSP);
void SGAutoMixTelemetryRecordShuffle(SGAutoMixEngineResult *result, BOOL applied, NSString *applyReason);

NSString *SGAutoMixTelemetrySummary(void);
NSString *SGAutoMixTelemetryShuffleStatus(void);
NSString *SGAutoMixTelemetryDetailsBlock(void);
