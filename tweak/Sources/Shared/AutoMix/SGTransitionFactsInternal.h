// AutoMix owns transition interpretation; PlayerState owns playback reports and locality.
// Lifecycle only, not a second facts API. All calls on main.
#import "SGTransitionFacts.h"
void SGAutoMixStartTransitionObserver(void);
void SGAutoMixRefreshTransition(void);
void SGAutoMixUpdateTransitionFacts(id _Nullable state, SGTransitionKind kind, BOOL timesKnown,
                                    double outStart, double outEnd, double inStart, double inEnd);
