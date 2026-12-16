// Apple Music-style inline Library Search Results for saved songs.
// Hooks YourLibrarySearchView to observe the search field and host SGRLibrarySongResultsView
// above YourLibraryContent.collectionView using a tracked contentInset.top delta.
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Core/SGTopController.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/Navigation/Links.h"
#import "Shared/LibrarySearch/SGRLibrarySongIndex.h"
#import "Library.h"
#import "LibrarySongSearchView.h"

static char kControllerKey;
static char kListControllerKey;

@interface SGRLibrarySongSearchController : NSObject
@property (nonatomic, weak) UIView *searchView;
@property (nonatomic, weak) UITextField *field;
@property (nonatomic, weak) UIScrollView *list;
@property (nonatomic, strong) SGRLibrarySongResultsView *resultsView;
@property (nonatomic) CGFloat addedInset;
@property (nonatomic) CGFloat baseInsetTop;
@property (nonatomic) CGFloat lastAppliedInsetTop;
@property (nonatomic) BOOL pendingSnapToTop;
@property (nonatomic) BOOL layingOut;
@property (nonatomic, strong) NSHashTable<UIView *> *hiddenEmptyViews;
@property (nonatomic, copy) NSString *lastQuery;
@property (nonatomic, strong) NSArray<SGRLibraryTrack *> *lastMatches;
@end

static BOOL sg_looksLikeEmptyState(UIView *view, UIView *ignoreView, NSUInteger *budget) {
    if (!view || view == ignoreView || view.hidden || view.alpha < 0.01) return NO;
    if (*budget == 0) return NO;
    (*budget)--;
    if ([view isKindOfClass:UILabel.class]) {
        NSString *text = ((UILabel *)view).text;
        if (text.length) {
            NSString *lower = text.lowercaseString;
            if ([lower containsString:@"couldn't find"] ||
                [lower containsString:@"couldn\u2019t find"] ||
                [lower containsString:@"try searching"] ||
                [lower containsString:@"no results"]) {
                return YES;
            }
        }
    }
    for (UIView *sub in view.subviews) {
        if (sg_looksLikeEmptyState(sub, ignoreView, budget)) return YES;
    }
    return NO;
}

@implementation SGRLibrarySongSearchController

- (instancetype)initWithSearchView:(UIView *)searchView {
    if (!(self = [super init])) return nil;
    _searchView = searchView;
    _hiddenEmptyViews = [NSHashTable weakObjectsHashTable];
    _resultsView = [SGRLibrarySongResultsView new];
    _resultsView.hidden = YES;
    _resultsView.onSelectTrack = ^(SGRLibraryTrack *track) {
        if (track.uri.length) SGOpenSpotifyURI([NSURL URLWithString:track.uri]);
    };
    _resultsView.onSeeAll = ^(NSArray<SGRLibraryTrack *> *matches, NSString *query) {
        SGRLibrarySongSearchAllController *vc = [[SGRLibrarySongSearchAllController alloc] initWithMatches:matches query:query];
        UIViewController *top = SGTopControllerInWindow(SGAppWindow(), nil, nil);
        if (top.navigationController) {
            [top.navigationController pushViewController:vc animated:YES];
        } else if (top) {
            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
            [top presentViewController:nav animated:YES completion:nil];
        }
    };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(indexUpdated) name:SGRLibrarySongIndexDidUpdateNotification object:nil];
    return self;
}

- (void)dealloc {
    if (_list && objc_getAssociatedObject(_list, &kListControllerKey) == self) {
        objc_setAssociatedObject(_list, &kListControllerKey, nil, OBJC_ASSOCIATION_ASSIGN);
    }
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)attachField:(UITextField *)field list:(UIScrollView *)list {
    if (field && _field != field) {
        _field = field;
        [field addTarget:self action:@selector(queryChanged) forControlEvents:UIControlEventEditingChanged];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(queryChanged) name:UITextFieldTextDidChangeNotification object:field];
        [SGRLibrarySongIndex.shared warmAndRefreshIfNeeded];
    }
    if (list && _list != list) {
        if (_list && objc_getAssociatedObject(_list, &kListControllerKey) == self) {
            objc_setAssociatedObject(_list, &kListControllerKey, nil, OBJC_ASSOCIATION_ASSIGN);
        }
        [self clearInsetOn:_list];
        [self restoreEmptyStateViews];
        _list = list;
        objc_setAssociatedObject(list, &kListControllerKey, self, OBJC_ASSOCIATION_ASSIGN);
        if (_resultsView.superview != list) [list addSubview:_resultsView];
    }
    [self layoutResults];
}

- (void)clearInsetOn:(UIScrollView *)scroll {
    if (!scroll || _addedInset <= 0) return;
    UIEdgeInsets inset = scroll.contentInset;
    if (fabs(inset.top - _lastAppliedInsetTop) <= 0.5) {
        inset.top = _baseInsetTop;
    } else {
        inset.top = MAX(0, inset.top - _addedInset);
    }
    scroll.contentInset = inset;
    _addedInset = 0;
    _lastAppliedInsetTop = inset.top;
    if (!scroll.isDragging && !scroll.isDecelerating) {
        CGFloat minY = -scroll.adjustedContentInset.top;
        if (scroll.contentOffset.y < minY - 0.5) {
            CGPoint offset = scroll.contentOffset;
            offset.y = minY;
            [scroll setContentOffset:offset animated:NO];
        }
    }
}

- (void)restoreEmptyStateViews {
    if (!_hiddenEmptyViews.count) return;
    for (UIView *v in _hiddenEmptyViews.allObjects) {
        v.hidden = NO;
    }
    [_hiddenEmptyViews removeAllObjects];
}

- (void)syncEmptyStateHidden:(BOOL)shouldHide {
    if (!shouldHide) {
        [self restoreEmptyStateViews];
        return;
    }
    UIScrollView *list = _list;
    if (!list) return;

    // 1. Collection view backgroundView (Spotify often mounts empty-state here).
    if ([list isKindOfClass:UICollectionView.class]) {
        UIView *bg = ((UICollectionView *)list).backgroundView;
        if (bg && bg != _resultsView && !bg.hidden) {
            bg.hidden = YES;
            [_hiddenEmptyViews addObject:bg];
        }
    }

    // 2. Non-scroll sibling subviews in list.superview containing empty-state text.
    UIView *parent = list.superview;
    for (UIView *sibling in parent.subviews) {
        if (sibling == list || sibling == _resultsView || sibling.hidden) continue;
        if ([sibling isKindOfClass:UIScrollView.class]) continue;
        NSUInteger budget = 64;
        if (sg_looksLikeEmptyState(sibling, _resultsView, &budget)) {
            sibling.hidden = YES;
            [_hiddenEmptyViews addObject:sibling];
        }
    }

    // 3. Visible cells / supplementary views / overlay subviews inside list matching empty-state text.
    for (UIView *sub in list.subviews) {
        if (sub == _resultsView || sub.hidden) continue;
        if ([sub isKindOfClass:UIImageView.class]) continue;
        NSUInteger budget = 48;
        if (sg_looksLikeEmptyState(sub, _resultsView, &budget)) {
            sub.hidden = YES;
            [_hiddenEmptyViews addObject:sub];
        }
    }
}

- (void)indexUpdated {
    if (_lastQuery.length) [self queryChanged];
}

- (void)queryChanged {
    NSString *query = _field.text ?: @"";
    _lastQuery = [query copy];
    if (!SGFlag(SGRKeyLibrarySongSearch, YES) || ![query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
        _pendingSnapToTop = NO;
        _lastMatches = @[];
        [self applyMatches:@[] query:@""];
        return;
    }
    _pendingSnapToTop = YES;
    __weak typeof(self) weakSelf = self;
    [SGRLibrarySongIndex.shared searchQuery:query completion:^(NSArray<SGRLibraryTrack *> *matches) {
        typeof(self) me = weakSelf;
        if (!me || ![me->_lastQuery isEqualToString:query]) return;
        me->_lastMatches = matches;
        [me applyMatches:matches query:query];
    }];
}

- (void)applyMatches:(NSArray<SGRLibraryTrack *> *)matches query:(NSString *)query {
    [_resultsView updateWithMatches:matches query:query];
    [self layoutResults];
}

- (void)layoutResults {
    if (_layingOut) return;
    UIScrollView *list = _list;
    if (!list) return;
    CGFloat w = list.bounds.size.width;
    if (w <= 1) return;
    _layingOut = YES;
    CGFloat desired = [_resultsView preferredHeightForWidth:w];
    if (desired <= 0) {
        _resultsView.hidden = YES;
        _pendingSnapToTop = NO;
        [self clearInsetOn:list];
        [self syncEmptyStateHidden:NO];
        _layingOut = NO;
        return;
    }
    BOOL wasHidden = _resultsView.hidden || _addedInset <= 0.5;
    _resultsView.hidden = NO;

    UIEdgeInsets inset = list.contentInset;
    BOOL insetChanged = NO;
    if (_addedInset <= 0.5) {
        _baseInsetTop = inset.top;
        inset.top = _baseInsetTop + desired;
        list.contentInset = inset;
        _addedInset = desired;
        _lastAppliedInsetTop = inset.top;
        insetChanged = YES;
    } else if (fabs(inset.top - _lastAppliedInsetTop) > 0.5) {
        // Spotify reset or updated contentInset.top during reload/search.
        _baseInsetTop = inset.top;
        inset.top = _baseInsetTop + desired;
        list.contentInset = inset;
        _addedInset = desired;
        _lastAppliedInsetTop = inset.top;
        insetChanged = YES;
    } else if (fabs(_addedInset - desired) > 0.5) {
        inset.top = _baseInsetTop + desired;
        list.contentInset = inset;
        _addedInset = desired;
        _lastAppliedInsetTop = inset.top;
        insetChanged = YES;
    }

    _resultsView.frame = CGRectMake(0, -desired, w, desired);
    if (_resultsView.superview != list) [list addSubview:_resultsView];
    if (list.subviews.lastObject != _resultsView) [list bringSubviewToFront:_resultsView];

    if (list.isDragging || list.isTracking) {
        _pendingSnapToTop = NO;
    } else if ((wasHidden || insetChanged || _pendingSnapToTop) && !list.isDecelerating) {
        CGFloat topOffsetY = -list.adjustedContentInset.top;
        if (wasHidden || _pendingSnapToTop || list.contentOffset.y <= -_baseInsetTop + 8.0) {
            if (fabs(list.contentOffset.y - topOffsetY) > 0.5) {
                CGPoint offset = list.contentOffset;
                offset.y = topOffsetY;
                [list setContentOffset:offset animated:NO];
            }
        }
    }

    [self syncEmptyStateHidden:YES];
    _layingOut = NO;
}

@end

static UITextField *findSearchField(UIView *root) {
    UIView *container = SGRFindByIdentifier(root, @"Components.Header.UI.Toolbar.SearchField", NULL);
    if (!container) return nil;
    return (UITextField *)SGFirstView(container, ^BOOL(UIView *v) { return [v isKindOfClass:UITextField.class]; });
}

%hook UICollectionView
- (void)layoutSubviews {
    %orig;
    SGRLibrarySongSearchController *ctrl = objc_getAssociatedObject(self, &kListControllerKey);
    if (ctrl) [ctrl layoutResults];
}
%end

%hook _TtC28YourLibrary_YourLibraryXImpl21YourLibrarySearchView
- (void)layoutSubviews {
    %orig;
    if (!SGFlag(SGRKeyLibrarySongSearch, YES)) return;
    UIView *view = (UIView *)self;
    SGRLibrarySongSearchController *ctrl = objc_getAssociatedObject(view, &kControllerKey);
    if (!ctrl) {
        ctrl = [[SGRLibrarySongSearchController alloc] initWithSearchView:view];
        objc_setAssociatedObject(view, &kControllerKey, ctrl, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    UITextField *field = findSearchField(view);
    UIScrollView *list = SGRLibraryListIn(view);
    [ctrl attachField:field list:list];
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC28YourLibrary_YourLibraryXImpl21YourLibrarySearchView"]);
}
