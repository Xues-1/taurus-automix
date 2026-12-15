#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRRestyle.h"
#import "Redesigned/Kit/SGRSurface.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"SPTArtistAboutViewController"), ^(UIViewController *c) {
        static char key;
        SGRSurfaceIn(SGRFindByIdentifier(c.viewIfLoaded, @"ArtistFactsView.Card", &key), 28);
    });
}
