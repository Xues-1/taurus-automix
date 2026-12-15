#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"

@interface SGRBrowseViewport : NSObject
@property CGRect placed;
@property UIEdgeInsets covered, written, added;
@property BOOL writing;
@property (nonatomic, weak) UIView *filters;
@end
@implementation SGRBrowseViewport
@end

static char viewportKey;

static void extendList(UIView *root, UIScrollView *list, BOOL top, BOOL bottom, UIView *filters) {
    if (!root.window || !list.superview || CGRectIsEmpty(list.frame)) return;
    SGRBrowseViewport *state = objc_getAssociatedObject(list, &viewportKey);
    if (state.writing) return;
    CGRect page = [root convertRect:root.bounds toView:list.superview];
    CGRect frame = list.frame;
    if (!state) {
        state = [SGRBrowseViewport new];
        state.placed = CGRectNull;
        objc_setAssociatedObject(list, &viewportKey, state, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UIEdgeInsets covered = state.covered;
    if (top && (CGRectIsNull(state.placed) || CGRectGetMinY(frame) != CGRectGetMinY(state.placed)))
        covered.top = MAX(0, CGRectGetMinY(frame) - CGRectGetMinY(page));
    if (bottom && (CGRectIsNull(state.placed) || CGRectGetMaxY(frame) != CGRectGetMaxY(state.placed)))
        covered.bottom = MAX(0, CGRectGetMaxY(page) - CGRectGetMaxY(frame));
    CGFloat y = top ? CGRectGetMinY(page) : CGRectGetMinY(frame);
    CGFloat end = bottom ? CGRectGetMaxY(page) : CGRectGetMaxY(frame);
    CGRect target = CGRectMake(frame.origin.x, y, frame.size.width, end - y);
    if (CGRectIsEmpty(target)) return;
    state.writing = YES;
    state.filters = filters;
    UIEdgeInsets inset = list.contentInset;
    if (inset.top == state.written.top) inset.top -= state.added.top;
    if (inset.bottom == state.written.bottom) inset.bottom -= state.added.bottom;
    CGFloat before = list.adjustedContentInset.top;
    CGPoint offset = list.contentOffset;
    if (!CGRectEqualToRect(frame, target)) list.frame = target;
    UIEdgeInsets system = list.adjustedContentInset;
    UIEdgeInsets added = UIEdgeInsetsMake(MAX(0, covered.top - (system.top - list.contentInset.top)), 0,
                                          MAX(0, covered.bottom - (system.bottom - list.contentInset.bottom)), 0);
    inset.top += added.top;
    inset.bottom += added.bottom;
    state.placed = target;
    state.covered = covered;
    state.written = inset;
    state.added = added;
    if (!UIEdgeInsetsEqualToEdgeInsets(list.contentInset, inset)) list.contentInset = inset;
    if (top && before != list.adjustedContentInset.top) {
        offset.y += before - list.adjustedContentInset.top;
        if (!CGPointEqualToPoint(offset, list.contentOffset)) list.contentOffset = offset;
    }
    UIEdgeInsets indicators = list.verticalScrollIndicatorInsets;
    if (top) indicators.top = inset.top;
    if (bottom) indicators.bottom = inset.bottom;
    if (!UIEdgeInsetsEqualToEdgeInsets(indicators, list.verticalScrollIndicatorInsets)) list.verticalScrollIndicatorInsets = indicators;
    state.writing = NO;
}

static void recents(UIView *root) {
    Class chip = NSClassFromString(@"_TtCE15Encore_ChipsKitO16EncoreFoundation6Encore8ChipView");
    static char key;
    UIView *view = SGFindRemembered(root, &key, ^BOOL(UIView *v) { return [v isKindOfClass:chip]; });
    for (UIView *up = view; up && up != root; up = up.superview) {
        if (up.superview.superview != root) continue;
        for (UIView *sibling in up.superview.subviews) {
            if (sibling == up || ![sibling isKindOfClass:UICollectionView.class] ||
                sibling.bounds.size.height <= up.bounds.size.height) continue;
            up.layer.zPosition = 1;
            up.superview.clipsToBounds = NO;
            extendList(root, (id)sibling, YES, YES, up);
            return;
        }
    }
}

%group SGRRecentsHit
%hook UICollectionView
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    SGRBrowseViewport *state = objc_getAssociatedObject(self, &viewportKey);
    UIView *filters = state.filters;
    if (filters && filters.superview == self.superview && !filters.hidden && filters.alpha > 0.01 &&
        [filters pointInside:[self convertPoint:point toView:filters] withEvent:event]) return NO;
    return %orig;
}
%end
%end

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    NSDictionary *lists = @{
        @"LiveEvents_LiveEventsPageImpl.LiveEventsPageViewController": @"LiveEventsPage.ContentScrollView",
        @"LiveEvents_GalleryPageImpl.GalleryPageViewController": @"GalleryPage.ContentScrollView",
        @"Creator_ReleasesPageImpl.ReleasesViewController": @"Releases.Page.CollectionView"
    };
    for (NSString *name in lists) {
        NSString *identifier = lists[name];
        BOOL top = [identifier isEqual:@"Releases.Page.CollectionView"];
        SGRPassController(NSClassFromString(name), ^(UIViewController *page) {
            static char key;
            UIView *root = page.viewIfLoaded;
            UIScrollView *list = (id)SGFindRemembered(root, &key, ^BOOL(UIView *v) {
                return [v.accessibilityIdentifier isEqual:identifier];
            });
            if ([list isKindOfClass:UIScrollView.class]) extendList(root, list, top, !top, nil);
        });
    }
    Class recent = NSClassFromString(@"Recents_RecentsPageImpl.RecentsViewController");
    if (!recent) return;
    %init(SGRRecentsHit);
    SGRPassController(recent, ^(UIViewController *page) {
        if (page.viewIfLoaded.window) recents(page.view);
    });
}
