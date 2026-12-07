#import <Foundation/Foundation.h>

void SGAutoMixDSPRegister(void);
void SGAutoMixDSPSetEnabled(BOOL enabled);
void SGAutoMixDSPUpdate(BOOL active, float darkness, float bassDip, float echoSend, float beatSeconds, BOOL loudnessActive);
void SGAutoMixDSPReset(void);
NSString *SGAutoMixDSPStatusSummary(void);
