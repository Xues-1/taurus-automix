#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPalette.h"
#import "Redesigned/Kit/SGRRestyle.h"
#import "Redesigned/Kit/SGRTokens.h"
#import "Search.h"

static const CGFloat kWashHeight = 480;
// The cover is 48pt; the other images in a result row are small glyphs.
static const CGFloat kMinimumArtwork = 40;
static char kState, kRow;

@interface SGRSearchWash : UIView
@property(nonatomic, weak) UICollectionView *list;
@property(nonatomic, weak) UICollectionViewCell *row;
@property(nonatomic, strong) UIImage *image;
@property(nonatomic, strong) UIImage *displayedImage;
@property(nonatomic) NSUInteger generation;
@end

@implementation SGRSearchWash
+ (Class)layerClass { return CAGradientLayer.class; }
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat height = self.bounds.size.height;
    if (height) ((CAGradientLayer *)self.layer).endPoint = CGPointMake(0.5, kWashHeight / height);
}
@end

static BOOL autocomplete(UICollectionView *list) {
    return [list.superview.accessibilityIdentifier isEqual:@"AutocompleteSERPViewController"];
}

static BOOL hasResults(UICollectionView *list) {
    if (autocomplete(list)) return list.numberOfSections > 0;
    return ([list.accessibilityIdentifier isEqual:@"search.results"] ||
            [list.superview.accessibilityIdentifier isEqual:@"FilterSERPViewController"]) &&
        list.numberOfSections && [list numberOfItemsInSection:0];
}

static BOOL suggestion(UICollectionViewCell *cell) {
    __block BOOL found = NO;
    SGForEachView(cell.contentView, ^(UIView *view) {
        if ([view.accessibilityIdentifier isEqual:@"Components.UI.AutocompleteRowSearch"]) found = YES;
    });
    return found;
}

// A missing cell may be offscreen. Only a complete scan proves there are no results.
static NSIndexPath *topPath(UICollectionView *list, BOOL *none) {
    if (!autocomplete(list)) return [NSIndexPath indexPathForItem:0 inSection:0];
    for (NSInteger section = 0, sections = list.numberOfSections; section < sections; section++) {
        for (NSInteger item = 0, items = [list numberOfItemsInSection:section]; item < items; item++) {
            NSIndexPath *path = [NSIndexPath indexPathForItem:item inSection:section];
            UICollectionViewCell *cell = [list cellForItemAtIndexPath:path];
            if (!cell) {
                // Scrolled past the suggestions: the result found while they showed keeps its place.
                SGRSearchWash *wash = objc_getAssociatedObject(list, &kState);
                return wash.row ? [list indexPathForCell:wash.row] : nil;
            }
            if (!suggestion(cell)) return path;
        }
    }
    if (none) *none = YES;
    return nil;
}

static UICollectionViewCell *top(UICollectionView *list, BOOL *none) {
    NSIndexPath *path = topPath(list, none);
    return path ? [list cellForItemAtIndexPath:path] : nil;
}

static BOOL samePath(NSIndexPath *a, NSIndexPath *b) { return a && b && a.section == b.section && a.item == b.item; }

static BOOL affectsTop(UICollectionView *list, NSArray<NSIndexPath *> *paths) {
    NSIndexPath *first = topPath(list, NULL);
    for (NSIndexPath *path in paths) if (samePath(path, first)) return YES;
    return NO;
}

static BOOL affectsTopSection(UICollectionView *list, NSIndexSet *sections) {
    NSIndexPath *first = topPath(list, NULL);
    return first && [sections containsIndex:first.section];
}

static void clear(UICollectionView *list) {
    SGRSearchWash *wash = objc_getAssociatedObject(list, &kState);
    if (!wash) return;
    if (list.backgroundView == wash) list.backgroundView = nil;
    objc_setAssociatedObject(wash.row, &kRow, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    wash.row = nil;
    objc_setAssociatedObject(list, &kState, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void sample(SGRSearchWash *wash, UIImage *image) {
    // An unloaded row in the same result set can cancel a pending read, not the color already on screen.
    if (!image) image = wash.displayedImage;
    if (wash.image == image) return;
    wash.image = image;
    NSUInteger generation = ++wash.generation;
    if (image == wash.displayedImage) return;
    __weak SGRSearchWash *weak = wash;
    [SGRPalette paletteForImage:image request:(SGRPaletteRequest){.mainColor = YES} completion:^(SGRPalette *palette) {
        SGRSearchWash *current = weak;
        UICollectionView *owner = current.list;
        if (!current || generation != current.generation || objc_getAssociatedObject(owner, &kState) != current ||
            !hasResults(owner)) return;
        BOOL none = NO;
        UICollectionViewCell *visible = top(owner, &none);
        if (none) { clear(owner); return; }
        if (visible && visible != current.row) return;
        if (owner.backgroundView && owner.backgroundView != current) return;
        UIColor *color = palette.fieldColor;
        current.displayedImage = color ? current.image : nil;
        if (!color) {
            owner.backgroundView = nil;
            return;
        }
        CAGradientLayer *layer = (CAGradientLayer *)current.layer;
        if (current.window && layer.colors && !UIAccessibilityIsReduceMotionEnabled()) {
            CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"colors"];
            fade.fromValue = ((CAGradientLayer *)layer.presentationLayer).colors ?: layer.colors;
            fade.duration = SGRCrossfade;
            [layer addAnimation:fade forKey:@"colors"];
        }
        layer.colors = @[(id)color.CGColor, (id)[color colorWithAlphaComponent:0].CGColor];
        owner.backgroundView = current;
    }];
}

static void forget(SGRSearchWash *wash) {
    if (wash.list.backgroundView == wash) wash.list.backgroundView = nil;
    wash.image = wash.displayedImage = nil;
    ++wash.generation;
}

static BOOL inspect(SGRSearchWash *wash, UICollectionViewCell *row, UIImageView *preferred) {
    __block UIImageView *cover = nil;
    __weak SGRSearchWash *weak = wash;
    SGForEachView(row.contentView, ^(UIView *view) {
        if (![view isKindOfClass:UIImageView.class]) return;
        UIImageView *art = (UIImageView *)view;
        SGRObserveImageForKey(art, &kState, ^(UIImageView *changed) {
            SGRSearchWash *current = weak;
            UICollectionViewCell *first = current.row;
            if (first && [changed isDescendantOfView:first] && hasResults(current.list) && top(current.list, NULL) == first)
                inspect(current, first, changed);
        });
        UIImage *image = art.image;
        if (image.size.width < kMinimumArtwork || image.size.height < kMinimumArtwork || image.isSymbolImage) return;
        // The incoming cover can load before Spotify removes the previous artwork view.
        if (!cover || art == preferred || (cover != preferred && image == wash.image)) cover = art;
    });
    sample(wash, cover.image);
    return cover != nil;
}

%group ResultLists
%hook SGRResultList
- (void)layoutSubviews {
    %orig;
    UICollectionView *list = (UICollectionView *)self;
    if (!hasResults(list)) { clear(list); return; }
    BOOL none = NO;
    UICollectionViewCell *row = top(list, &none);
    if (!row) {
        if (none) clear(list);
        return;
    }
    SGRSearchWash *wash = objc_getAssociatedObject(list, &kState);
    if (wash.row == row || (list.backgroundView && list.backgroundView != wash)) return;
    // While typing, another result can take the top without a reload; a reused row has already left wash.row.
    BOOL replaced = wash.row && autocomplete(list);
    if (!wash) {
        wash = [SGRSearchWash new];
        wash.userInteractionEnabled = NO;
        wash.accessibilityElementsHidden = YES;
        wash.list = list;
        objc_setAssociatedObject(list, &kState, wash, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    objc_setAssociatedObject(wash.row, &kRow, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    wash.row = row;
    objc_setAssociatedObject(row, &kRow, wash, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (!inspect(wash, row, nil) && replaced) forget(wash);
}
- (void)reloadData {
    clear((UICollectionView *)self);
    %orig;
}
- (void)reloadItemsAtIndexPaths:(NSArray *)paths {
    if (affectsTop((UICollectionView *)self, paths)) clear((UICollectionView *)self);
    %orig;
}
- (void)reconfigureItemsAtIndexPaths:(NSArray *)paths {
    if (affectsTop((UICollectionView *)self, paths)) clear((UICollectionView *)self);
    %orig;
}
- (void)insertItemsAtIndexPaths:(NSArray *)paths {
    if (affectsTop((UICollectionView *)self, paths)) clear((UICollectionView *)self);
    %orig;
}
- (void)deleteItemsAtIndexPaths:(NSArray *)paths {
    if (affectsTop((UICollectionView *)self, paths)) clear((UICollectionView *)self);
    %orig;
}
- (void)moveItemAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to {
    if (affectsTop((UICollectionView *)self, @[from, to])) clear((UICollectionView *)self);
    %orig;
}
- (void)reloadSections:(NSIndexSet *)sections {
    if (affectsTopSection((UICollectionView *)self, sections)) clear((UICollectionView *)self);
    %orig;
}
- (void)insertSections:(NSIndexSet *)sections {
    if (affectsTopSection((UICollectionView *)self, sections)) clear((UICollectionView *)self);
    %orig;
}
- (void)deleteSections:(NSIndexSet *)sections {
    if (affectsTopSection((UICollectionView *)self, sections)) clear((UICollectionView *)self);
    %orig;
}
- (void)moveSection:(NSInteger)from toSection:(NSInteger)to {
    NSMutableIndexSet *moved = [NSMutableIndexSet indexSetWithIndex:from];
    [moved addIndex:to];
    if (affectsTopSection((UICollectionView *)self, moved)) clear((UICollectionView *)self);
    %orig;
}
%end

%hook _TtC12Element_List18CollectionViewCell
- (void)prepareForReuse {
    SGRSearchWash *wash = objc_getAssociatedObject(self, &kRow);
    if (wash) {
        wash.row = nil;
        ++wash.generation;
        wash.image = wash.displayedImage;
        objc_setAssociatedObject(self, &kRow, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
}
%end

// A placeholder can be replaced with an entirely new image view after the row was laid out.
%hook UIImageView
- (void)didMoveToWindow {
    %orig;
    if (!self.window) return;
    for (UIView *v = self.superview; v; v = v.superview) {
        if (![v isKindOfClass:UICollectionViewCell.class]) continue;
        SGRSearchWash *wash = objc_getAssociatedObject(v, &kRow);
        if (wash && hasResults(wash.list) && top(wash.list, NULL) == v) inspect(wash, (UICollectionViewCell *)v, self);
        break;
    }
}
%end
%end

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGEnabled(SGRKeySearchResultColor)) return;
    Class list = NSClassFromString(@"_TtC18Search_FeatureImpl29TouchCancellingCollectionView");
    if (list) {
        %init(ResultLists, SGRResultList = list);
    }
}
