#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"PlaylistArtwork_EditPlaylistCoverArtPageImpl.EditPlaylistCoverArtView"), ^(UIView *v) {
        SGRGlassIdentifiedControls(v, @[@"Encore.Button.Tertiary", @"Encore.Button.Primary"]);
    });
    SGRPassController(NSClassFromString(@"PlaylistCuration_CoverArtSnakeImpl.SnakeViewController"), ^(UIViewController *c) {
        SGRGlassIdentifiedControls(c.viewIfLoaded, @[@"Components.UI.PrimaryButton"]);
    });
}
