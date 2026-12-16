#import <Foundation/Foundation.h>

FOUNDATION_EXPORT void SGAutoMixDualDeckSetupObservers(void);

FOUNDATION_EXPORT void SGAutoMixDualDeckArm(NSString *fromURI,
                                            NSString *fromPath,
                                            double fromDuration,
                                            double fromPos,
                                            NSString *toURI,
                                            NSString *toPath,
                                            double blendSeconds);

FOUNDATION_EXPORT void SGAutoMixDualDeckDisarm(void);
FOUNDATION_EXPORT void SGAutoMixDualDeckAbortNow(void);
FOUNDATION_EXPORT BOOL SGAutoMixDualDeckIsActive(void);
