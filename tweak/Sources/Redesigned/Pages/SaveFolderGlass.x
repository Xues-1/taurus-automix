#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRChips.h"
#import "Redesigned/Kit/SGRRestyle.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"PlaylistCuration_AddToPlaylistImpl.ATPMainView"), ^(UIView *v) {
        static char key;
        UIView *row = SGRFindByIdentifier(v, @"NewPlaylist.Row.AddToPlaylist", &key);
        SGForEachView(row, ^(UIView *box) {
            if ([box isMemberOfClass:UIView.class] && CGSizeEqualToSize(box.bounds.size, CGSizeMake(48, 48)) &&
                SGRChildOfClass(box, NSClassFromString(@"SPTEncoreIconView"))) SGRGlassFlatBox(box, NO);
        });
        SGRGlassIdentifiedControls(v, @[@"SavedInHeaderAddToPlaylist.back", @"Components.Header.UI.Toolbar.SearchField",
                                        @"Components.Header.UI.Toolbar.ButtonContainer"]);
    });
}
