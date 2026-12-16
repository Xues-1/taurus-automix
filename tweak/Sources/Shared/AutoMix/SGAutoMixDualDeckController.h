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
FOUNDATION_EXPORT BOOL SGAutoMixDualDeckCurrentWindow(NSString * _Nullable * _Nullable outFromURI,
                                                      NSString * _Nullable * _Nullable outToURI,
                                                      double * _Nullable outStart,
                                                      double * _Nullable outEnd,
                                                      double * _Nullable inStart,
                                                      double * _Nullable inEnd);
