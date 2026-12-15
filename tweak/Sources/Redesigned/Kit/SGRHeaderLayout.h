#import <UIKit/UIKit.h>

// Insets are physical. A nested toolbar may already be inset, or report zero while its
// page/window still has an exclusion. Intersect the edges, don't add their insets.
static inline CGRect SGRHeaderBoundsWithMargin(UIView *view, CGFloat margin) {
    CGRect bounds = view.bounds;
    CGFloat left = CGRectGetMinX(bounds), right = CGRectGetMaxX(bounds);
    for (UIView *host = view; host; host = host.superview) {
        UIEdgeInsets insets = host.safeAreaInsets;
        if (!insets.left && !insets.right) continue;
        CGRect safe = UIEdgeInsetsInsetRect(host.bounds, UIEdgeInsetsMake(0, insets.left, 0, insets.right));
        // A full-width page must travel with its controls during a swipe back.
        if (host.bounds.size.width == bounds.size.width)
            safe.origin.x = bounds.origin.x + insets.left;
        else
            safe = [view convertRect:safe fromView:host];
        if (insets.left) left = MAX(left, CGRectGetMinX(safe) + margin);
        if (insets.right) right = MIN(right, CGRectGetMaxX(safe) - margin);
    }
    bounds.origin.x = left;
    bounds.size.width = MAX(0, right - left);
    return bounds;
}

static inline CGRect SGRHeaderBounds(UIView *view) {
    return SGRHeaderBoundsWithMargin(view, 0);
}

static inline CGFloat SGRHeaderX(CGRect bounds, BOOL rtl, CGFloat fromLeading, CGFloat width) {
    return rtl ? CGRectGetMaxX(bounds) - fromLeading - width : CGRectGetMinX(bounds) + fromLeading;
}
