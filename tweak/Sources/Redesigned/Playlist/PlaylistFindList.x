#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRRestyle.h"

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    SGRPassController(NSClassFromString(@"ListUXPlatform_FreeTierPlaylistImpl.FTPSearchViewController"), ^(UIViewController *c) {
        static char key, written, added;
        UIView *root = c.viewIfLoaded;
        UIScrollView *list = (id)SGRFindByIdentifier(root, @"SPTFreeTierPlaylistSearchTableView", &key);
        if (!root.window || ![list isKindOfClass:UIScrollView.class] || list.superview != root) return;
        CGRect frame = list.frame;
        CGFloat gap = CGRectGetHeight(root.bounds) - CGRectGetMaxY(frame);
        if (gap <= 0.5) return;
        frame.size.height += gap;
        UIEdgeInsets inset = list.contentInset;
        NSNumber *last = objc_getAssociatedObject(list, &written);
        if (last && fabs(last.doubleValue - inset.bottom) <= 0.5) inset.bottom -= [objc_getAssociatedObject(list, &added) doubleValue];
        inset.bottom += gap;
        objc_setAssociatedObject(list, &added, @(gap), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(list, &written, @(inset.bottom), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        list.frame = frame;
        if (!UIEdgeInsetsEqualToEdgeInsets(inset, list.contentInset)) list.contentInset = inset;
        UIEdgeInsets indicator = list.verticalScrollIndicatorInsets;
        if (indicator.bottom != inset.bottom) {
            indicator.bottom = inset.bottom;
            list.verticalScrollIndicatorInsets = indicator;
        }
    });
}
