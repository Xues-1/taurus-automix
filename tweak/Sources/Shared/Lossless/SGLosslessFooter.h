// A single Lossless download row lives in Spotify's context-menu footer.
#import <UIKit/UIKit.h>

static NSString *const kSGLosslessFooterID = @"SGLosslessFooter";

// Keep one row only. Spotify's own footer, if present, takes precedence.
static inline BOOL SGLosslessFooterPlace(UITableView *table, UIControl *row, CGFloat width, CGFloat rowHeight) {
    UIView *box = row.superview;
    if (![box.accessibilityIdentifier isEqualToString:kSGLosslessFooterID]) {
        UIView *footer = table.tableFooterView;
        if ([footer.accessibilityIdentifier isEqualToString:kSGLosslessFooterID]) {
            box = footer;
        } else if (!footer || footer.bounds.size.height < 1) {
            box = [UIView new];
            box.accessibilityIdentifier = kSGLosslessFooterID;
            box.backgroundColor = UIColor.clearColor;
        } else {
            return NO;
        }
        [box addSubview:row];
    }
    BOOL changed = table.tableFooterView != box ||
        fabs(box.bounds.size.width - width) > 0.5 || fabs(box.bounds.size.height - rowHeight) > 0.5;
    if (changed) {
        [UIView performWithoutAnimation:^{
            box.frame = CGRectMake(0, 0, width, rowHeight);
            row.frame = box.bounds;
            table.tableFooterView = box;
            [table invalidateIntrinsicContentSize];
            [table layoutIfNeeded];
        }];
    } else if (!CGRectEqualToRect(row.frame, box.bounds)) {
        row.frame = box.bounds;
    }
    return YES;
}
