#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"PlaylistCreation_CreatePlaylistImpl.CreatePlaylistView"), ^(UIView *root) {
        SGRGlassIdentifiedControls(root, @[@"cancel-button"]);
    });
}
