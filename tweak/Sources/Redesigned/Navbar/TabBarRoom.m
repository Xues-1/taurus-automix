#import "TabBarRoom.h"
#import "Core/SGLog.h"

static const CGFloat kStockRow = 49;
static CGFloat sg_room, sg_glassHeight;

CGFloat SGRTabBarRoom(void) { return sg_room; }

CGFloat SGRTabBarGlassHeight(UITabBar *bar, UIView *stock) {
    // Measuring with our own additional inset would grow it on every pass.
    if (sg_room < 0.5 || sg_glassHeight <= 0)
        sg_glassHeight = [bar sizeThatFits:CGSizeMake(stock.bounds.size.width, kStockRow)].height;
    return sg_glassHeight;
}

void SGRMakeTabBarRoom(UIViewController *container, UIView *stock, UITabBar *bar) {
    if (!bar.window || !container.isViewLoaded || ![stock isDescendantOfView:container.view]) return;
    UIEdgeInsets extra = container.additionalSafeAreaInsets;
    CGFloat inset = container.view.safeAreaInsets.bottom - extra.bottom;
    CGFloat height = SGRTabBarGlassHeight(bar, stock);
    BOOL compact = container.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassCompact;
    CGFloat room = compact ? MAX(0, ceil(height - kStockRow - inset)) : 0;
    if (fabs(extra.bottom - room) < 0.5) return;
    sg_room = extra.bottom = room;
    container.additionalSafeAreaInsets = extra;
    SGLog(@"tab bar: %.0f pt of room made under Spotify's bar for the glass bar's %.0f, over an inset of %.0f", room, height, inset);
}

void SGRReleaseTabBarRoom(UIViewController *container) {
    if (sg_room <= 0) return;
    UIEdgeInsets extra = container.additionalSafeAreaInsets;
    extra.bottom -= sg_room;
    sg_room = 0;
    container.additionalSafeAreaInsets = extra;
}
