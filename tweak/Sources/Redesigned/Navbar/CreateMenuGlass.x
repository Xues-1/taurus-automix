#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRRestyle.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRSurface.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"_TtC29CreateMenu_CreateMenuPageImpl24CreateMenuViewController"), ^(UIViewController *c) {
        static char key;
        UIView *card = SGRFindByIdentifier(c.viewIfLoaded, @"CreateMenu.ScrollView", &key);
        if (card.window) SGRSurfaceIn(card, card.layer.cornerRadius);
    });
}
