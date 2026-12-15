#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"SPTEqualizerViewController"), ^(UIViewController *c) {
        UIView *root = c.viewIfLoaded, *eq = SGRChildOfClass(root, NSClassFromString(@"SPTEqualizerView"));
        if (!root.window || !eq) return;
        CGRect frame = UIEdgeInsetsInsetRect(root.bounds, UIEdgeInsetsMake(root.safeAreaInsets.top, 0, 0, 0));
        if (!CGRectEqualToRect(eq.frame, frame)) eq.frame = frame;
    });
    SGRPassView(NSClassFromString(@"SPTEqualizerView"), ^(UIView *eq) {
        UIView *column = SGRChildOfClass(eq, NSClassFromString(@"SPTEqualizerColumnView"));
        UIView *list = SGRChildOfClass(eq, NSClassFromString(@"SPTTableView"));
        if (!column || !list) return;
        CGRect frame = UIEdgeInsetsInsetRect(eq.bounds, UIEdgeInsetsMake(CGRectGetMaxY(column.frame), 0, 0, 0));
        if (!CGRectEqualToRect(list.frame, frame)) list.frame = frame;
    });
}
