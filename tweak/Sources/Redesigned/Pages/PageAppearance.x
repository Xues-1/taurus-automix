#import "Core/SGCore.h"
#import "Pages.h"
#import "Redesigned/Kit/SGRPass.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    NSMutableSet<Class> *bars = [NSMutableSet set];
    for (NSString *name in @[@"SPNavigationBar", @"ContainerUI_NavigationBarKit.SPNavigationBar",
                             @"_TtC28ContainerUI_NavigationBarKit15SPNavigationBar"]) {
        Class cls = NSClassFromString(name);
        if (cls) [bars addObject:cls];
    }
    for (Class cls in bars)
        SGRPassView(cls, ^(UIView *v) { SGRLayoutPageBar((UINavigationBar *)v); });
    void (^layoutBar)(UIView *) = ^(UIView *bar) {
        for (Class cls in bars) if ([bar isKindOfClass:cls]) {
            SGRLayoutPageBar((UINavigationBar *)bar);
            break;
        }
    };
    SGRPassView(NSClassFromString(@"_UINavigationBarContentView"), ^(UIView *v) {
        layoutBar(v.superview);
    });
    SGRPassView(NSClassFromString(@"_UINavigationBarTitleControl"), ^(UIView *v) {
        layoutBar(v.superview.superview);
    });
}
