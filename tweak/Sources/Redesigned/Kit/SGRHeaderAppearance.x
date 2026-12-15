#import "Core/SGUIMode.h"
#import "SGRHeaderClip.h"
#import "SGRPlayingBarsView.h"
#import "SGRAnimatedCovers.h"

%hook UIViewController
- (void)viewWillDisappear:(BOOL)animated {
    SGRHeaderPageWillDisappear(self);
    [SGRExtraCovers() changed];
    %orig;
}
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    SGRHeaderPageDidAppear(self, NO);
    [SGRExtraCovers() changed];
    SGRPlayingBarsVisibilityChanged();
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    SGRHeaderPageDidAppear(self, YES);
    [SGRExtraCovers() changed];
    SGRPlayingBarsVisibilityChanged();
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
}
