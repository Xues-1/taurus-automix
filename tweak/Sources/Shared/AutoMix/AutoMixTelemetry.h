#import <Foundation/Foundation.h>
#import "AutoMixQueueEngine.h"

void SGAutoMixTelemetryRecordTransition(BOOL usedAutoMix);
void SGAutoMixTelemetryRecordShuffle(SGAutoMixEngineResult *result, BOOL applied);

NSString *SGAutoMixTelemetrySummary(void);
NSString *SGAutoMixTelemetryShuffleStatus(void);
NSString *SGAutoMixTelemetryDetailsBlock(void);
