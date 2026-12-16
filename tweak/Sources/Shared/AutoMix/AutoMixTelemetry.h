#import <Foundation/Foundation.h>
#import "AutoMixQueueEngine.h"

#ifdef __cplusplus
extern "C" {
#endif

void SGAutoMixTelemetrySetShuffling(BOOL active);
void SGAutoMixTelemetryRecordTransition(BOOL usedServerPlan, BOOL usedEchoOut);
void SGAutoMixTelemetryRecordDualDeckTransition(BOOL lockedHandover, float ncc);
void SGAutoMixTelemetryRecordShuffle(SGAutoMixEngineResult *result, BOOL applied, NSString *applyReason);
NSString *SGAutoMixTelemetrySummary(void);
NSString *SGAutoMixTelemetryShuffleStatus(void);
NSString *SGAutoMixTelemetryDetailsBlock(void);

#ifdef __cplusplus
}
#endif
