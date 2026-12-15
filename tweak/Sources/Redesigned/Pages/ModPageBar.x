#import "Core/SGCore.h"
#import "Settings/SGPage.h"
#import "Pages.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGSettingsBarLayout = ^(SGPage *page) {
        if (page.navigationController.topViewController == page && SGRPageWantsBar(page))
            SGRLayoutPageBar(page.navigationController.navigationBar);
    };
}
