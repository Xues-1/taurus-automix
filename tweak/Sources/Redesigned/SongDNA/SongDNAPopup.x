#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRSurface.h"
#import "Redesigned/Kit/SGRRestyle.h"
#import "Redesigned/Kit/SGRChips.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassView(NSClassFromString(@"SongDNA_MapKit.DNAPopupView"), ^(UIView *popup) {
        static char key;
        UIView *button = SGRFindByIdentifier(popup, @"dna-blend-button-cta", &key);
        UIView *card = button;
        while (card && card.superview != popup) card = card.superview;
        if (!card) return;
        SGRSurfaceIn(card, 16);
        SGRGlassFlatBox(button, NO);
    });
}
