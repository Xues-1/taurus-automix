#import <Foundation/Foundation.h>

void SGAutoMixEchoOutDSPRegister(void);
void SGAutoMixEchoOutDSPArm(double secondsUntilEnd, double beatSeconds);
void SGAutoMixEchoOutDSPOnTrackSwitch(void);
void SGAutoMixEchoOutDSPDisarm(void);
NSString *SGAutoMixEchoOutDSPStatus(void);
