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

@interface SGRLibrarySongSearchController : NSObject
@property (nonatomic, weak) UIView *searchView;
@property (nonatomic, weak) UITextField *field;
@property (nonatomic, weak) UIScrollView *list;
@property (nonatomic, strong) SGRLibrarySongResultsView *resultsView;
@property (nonatomic) CGFloat addedInset;
@property (nonatomic, copy) NSString *lastQuery;
@property (nonatomic, strong) NSArray<SGRLibraryTrack *> *lastMatches;
@end

@implementation SGRLibrarySongSearchController

- (instancetype)initWithSearchView:(UIView *)searchView {
    if (!(self = [super init])) return nil;
    _searchView = searchView;
    _resultsView = [SGRLibrarySongResultsView new];
    _resultsView.hidden = YES;
    _resultsView.onSelectTrack = ^(SGRLibraryTrack *track) {
        if (track.uri.length) SGOpenSpotifyURI([NSURL URLWithString:track.uri]);
    };
    __weak typeof(self) weakSelf = self;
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
        [self clearInsetOn:_list];
        _list = list;
        if (_resultsView.superview != list) [list addSubview:_resultsView];
    }
    [self layoutResults];
}

- (void)clearInsetOn:(UIScrollView *)scroll {
    if (!scroll || _addedInset <= 0) return;
    UIEdgeInsets inset = scroll.contentInset;
    inset.top = MAX(0, inset.top - _addedInset);
    scroll.contentInset = inset;
    _addedInset = 0;
}

- (void)indexUpdated {
    if (_lastQuery.length) [self queryChanged];
}

- (void)queryChanged {
    NSString *query = _field.text ?: @"";
    _lastQuery = [query copy];
    if (!SGFlag(SGRKeyLibrarySongSearch, YES) || ![query stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) {
        _lastMatches = @[];
        [self applyMatches:@[] query:@""];
        return;
    }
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
    UIScrollView *list = _list;
    if (!list) return;
    CGFloat w = list.bounds.size.width;
    if (w <= 1) return;
    CGFloat desired = [_resultsView preferredHeightForWidth:w];
    if (desired <= 0) {
        _resultsView.hidden = YES;
        [self clearInsetOn:list];
        return;
    }
    _resultsView.hidden = NO;
    if (fabs(_addedInset - desired) > 0.5) {
        CGFloat delta = desired - _addedInset;
        UIEdgeInsets inset = list.contentInset;
        inset.top += delta;
        list.contentInset = inset;
        _addedInset = desired;
    }
    _resultsView.frame = CGRectMake(0, -desired, w, desired);
}

@end

static UITextField *findSearchField(UIView *root) {
    UIView *container = SGRFindByIdentifier(root, @"Components.Header.UI.Toolbar.SearchField", NULL);
    if (!container) return nil;
    return (UITextField *)SGFirstView(container, ^BOOL(UIView *v) { return [v isKindOfClass:UITextField.class]; });
}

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
