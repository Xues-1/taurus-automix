#import "Core/SGUIMode.h"
#import "SGRHeaderClip.h"
#import "SGRPlayingBarsView.h"
#if __has_include("SGRAnimatedCovers.h")
#import "SGRAnimatedCovers.h"
#define SGR_HAS_ANIMATED_COVERS 1
#else
#define SGR_HAS_ANIMATED_COVERS 0
#endif

%hook UIViewController
- (void)viewWillDisappear:(BOOL)animated {
    SGRHeaderPageWillDisappear(self);
#if SGR_HAS_ANIMATED_COVERS
    [SGRExtraCovers() changed];
#endif
    %orig;
}
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    SGRHeaderPageDidAppear(self, NO);
#if SGR_HAS_ANIMATED_COVERS
    [SGRExtraCovers() changed];
#endif
    SGRPlayingBarsVisibilityChanged();
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    SGRHeaderPageDidAppear(self, YES);
#if SGR_HAS_ANIMATED_COVERS
    [SGRExtraCovers() changed];
#endif
    SGRPlayingBarsVisibilityChanged();
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
}
