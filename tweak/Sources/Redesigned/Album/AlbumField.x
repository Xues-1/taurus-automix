// Album redesign: the artwork field behind the whole page, and what the switch forces.
//
// Tree (trees/clean/album/01.txt:22). The page is CreativeWorkPlatform.CreativeWorkTemplateView, and it
// holds, in this order: the header's color wash (a LegacyUI HeaderView the height of the header, with
// Spotify's GradientView in it), CreativeWorkPlatform.Tab with the scrolling list inside it, the sticky
// HeaderNavigationBar, and the two controls Spotify floats over the page, shuffle and play. Nothing of it
// scrolls except what is inside the Tab, so a field put behind the lot stays still while the cover at the
// top of the header slides up over it -- which is what the Music app does with the page color.
//
// So the field is the page's bottom-most view, the size of the view and bleeding past it, with no backdrop
// of its own: the sharp cover at the top of the header is the picture, and AlbumHeader.x fades it into
// exactly this field's color, and conceals Spotify's wash so the field is what shows. What Spotify paints
// over the field -- the list and every row, all of them the base surface -- is kept clear by the Kit's
// repaint hook while sgr_albumRoot is this page, and by the list's own pass below, which paints itself
// rather than through a layer the repaint hook would hear about.
//
// A full-screen cover joins the field at its foot. Cards keep the whole-cover colour.
//
// The page is the album's by its identifier, which is how Native/Album/Album.x has told it apart since it
// shipped: the artist page is TemplateKit's TemplateView instead. A podcast's episode page is built from
// this same template (trees/continuous/1.txt 2026-09-20: CreativeWorkTemplateView over Element_List cells
// of EpisodePage_ModernEpisodePageImpl), so it is given the field too, and everything below that holds for
// the album holds for it. What it puts on the field is its own -- a description, a comments card, Episode
// Transcript, See all episodes -- and only the paint is taken off it; AlbumHeader.x and AlbumSections.x
// look for the album's own elements and find none of them there.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Album.h"

static NSString *const kPageIdentifier = @"CreativeWorkPlatform.CreativeWorkTemplateView";

static char kFieldKey;

#pragma mark - the page

// Where a cell of a list is: the page it is on, and whether it is a row of the page's own list rather than a card
// inside one of its carousels -- a card is a cell of the same class, and the row that carries the carousel decides
// for it (Artist/ArtistSections.x). Worked out once the cell is in a window and kept on it, since a cell never
// leaves its list nor the list its page; every cell of the class asks on every pass, Home's and Search's included.
@interface SGRAlbumPlace : NSObject
@property (nonatomic, weak) UIView *page;
@property (nonatomic) BOOL pageCell;
// pagesFound when no page was found: a cell measured before Spotify names its page looks again once one turns up.
@property (nonatomic) NSInteger pagesFound;
@end

@implementation SGRAlbumPlace
@end

static char kPlaceKey;
static NSInteger pagesFound;
static __weak UIView *lastPage;

static SGRAlbumPlace *placeOf(UIView *cell) {
    SGRAlbumPlace *place = objc_getAssociatedObject(cell, &kPlaceKey);
    if (place.page || (place && place.pagesFound == pagesFound)) return place;
    place = [SGRAlbumPlace new];
    BOOL nested = NO;
    for (UIView *v = cell; v; v = v.superview) {
        if (v != cell && [v isKindOfClass:UICollectionViewCell.class]) nested = YES;
        if ([v.accessibilityIdentifier isEqualToString:kPageIdentifier]) {
            place.page = v;
            place.pageCell = !nested;
            break;
        }
    }
    if (place.page && place.page != lastPage) {
        lastPage = place.page;
        pagesFound++;
    }
    place.pagesFound = pagesFound;
    if (cell.window) objc_setAssociatedObject(cell, &kPlaceKey, place, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return place;
}

UIView *SGRAlbumPageOf(UIView *view) {
    if ([view isKindOfClass:UICollectionViewCell.class]) return placeOf(view).page;
    for (UIView *v = view; v; v = v.superview) {
        if ([v.accessibilityIdentifier isEqualToString:kPageIdentifier]) return v;
    }
    return nil;
}

static BOOL isPageCell(UIView *cell) {
    SGRAlbumPlace *place = placeOf(cell);
    return place.pageCell && place.page;
}

#pragma mark - the page's field

UIColor *SGRAlbumFieldColor(UIView *view) {
    SGRArtworkField *field = SGRPageFieldOn(view, &kFieldKey);
    return field.fieldColor ?: SGRNeutralField();
}

UIColor *SGRAlbumResolvedColor(UIView *view) {
    return SGRPageFieldOn(view, &kFieldKey).resolvedColor;
}

void SGRAlbumSetArtwork(UIView *view, UIImage *image) {
    SGRArtworkField *field = SGRPageFieldOn(view, &kFieldKey);
    field.mainColor = !SGRPageFullCover(SGRKeyAlbumFullCover);
    if (image) [field setArtwork:image identity:nil animated:YES];
    else [field clearArtwork];
}

void SGRAlbumSetSpotifyColor(UIView *view, UIColor *color) {
    if (color) [SGRPageFieldOn(view, &kFieldKey) setProvisionalColor:color];
}

void SGRAlbumSetCoverColor(UIView *view, UIColor *color) {
    SGRPageFieldOn(view, &kFieldKey).overrideColor = color;
}

SGRArtworkField *SGRAlbumField(UIView *view) {
    return SGRPageFieldOn(view, &kFieldKey);
}

%hook _TtC28CreativeWorkPlatform_PageKit24CreativeWorkTemplateView
- (void)layoutSubviews {
    %orig;
    UIView *page = (UIView *)self;
    if (page.bounds.size.height < 200) return;
    // The page the repaint hook keeps clear is the one laying out, which is the one on screen; an album
    // pushed over this one sets itself from its own pass, and this one sets itself again coming back.
    sgr_albumRoot = page;
    SGRPageFieldIn(page, &kFieldKey, @"album");
    SGRClearPageNavigationBar(page);
}
%end

void SGRClearPageNavigationBar(UIView *view) {
    static char kInstalledKey;
    UIResponder *responder = view;
    while (responder && !([responder isKindOfClass:UIViewController.class]
                          && [((UIViewController *)responder).parentViewController isKindOfClass:UINavigationController.class]))
        responder = responder.nextResponder;
    UIViewController *page = (UIViewController *)responder;
    if (!page) return;
    UINavigationItem *item = page.navigationItem;
    // The item keeps a copy of each appearance it is given, so what is compared is what it handed back after ours.
    NSArray<UINavigationBarAppearance *> *installed = objc_getAssociatedObject(item, &kInstalledKey);
    if (installed && item.standardAppearance == installed[0] && item.scrollEdgeAppearance == installed[1] &&
        item.compactAppearance == installed[2] && item.compactScrollEdgeAppearance == installed[3]) return;
    UINavigationBarAppearance *clear = [page.navigationController.navigationBar.standardAppearance copy] ?: [UINavigationBarAppearance new];
    [clear configureWithTransparentBackground];
    item.standardAppearance = clear;
    item.scrollEdgeAppearance = clear;
    item.compactAppearance = clear;
    item.compactScrollEdgeAppearance = clear;
    objc_setAssociatedObject(item, &kInstalledKey, @[item.standardAppearance, item.scrollEdgeAppearance,
        item.compactAppearance, item.compactScrollEdgeAppearance], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// The list paints itself the base surface from its own pass. Its collection view is a private class whose
// name carries a build hash, so the list view around it -- one public name, one child -- is where it is
// cleared.
%hook _TtC32CreativeWorkPlatform_TemplateKit28CreativeWorkTemplateListView
- (void)layoutSubviews {
    %orig;
    UIView *list = (UIView *)self;
    if (!SGRAlbumPageOf(list)) return;
    if (list.backgroundColor && SGIsBaseSurface(list.backgroundColor.CGColor)) list.backgroundColor = UIColor.clearColor;
    for (UIView *sub in list.subviews) {
        if (sub.backgroundColor && SGIsBaseSurface(sub.backgroundColor.CGColor)) sub.backgroundColor = UIColor.clearColor;
    }
}
%end

// An album card of a discovery section switched back on (More by, You might also like) paints the base surface
// behind its caption, a black box on the field. Only the card's own paint goes: its artwork, badges and
// placeholder are views of their own. Spotify paints it before the card is attached, so no color hook hears it;
// it is cleared on the pass of the cell it is in, which a card has to itself when it is reused.
static void clearCards(UIView *cell) {
    SGForEachView(cell, ^(UIView *v) {
        if (![v.accessibilityIdentifier isEqualToString:@"Components.UI.ContentCardAlbum"]) return;
        CGColorRef color = v.layer.backgroundColor;
        if (color && SGIsBaseSurface(color)) v.backgroundColor = UIColor.clearColor;
    });
}

// Every cell of the list paints the base surface too, and the repaint hook misses it: a cell is painted
// before it is inside the page, and a reused one brings its old paint with it. On the episode page the
// Episode Transcript row, the empty section under it and the rule under that sat on black bands (device,
// trees/continuous/1.txt 2026-09-20).
%hook _TtC12Element_List18CollectionViewCell
- (void)layoutSubviews {
    %orig;
    UIView *cell = (UIView *)self;
    if (isPageCell(cell)) SGRClearCellPaint(cell);
    if (SGRAlbumPageOf(cell)) clearCards(cell);
}
%end

// A separate paint layer keeps even the neutral field opaque through the page's base-surface repaint hook.
static NSHashTable<UIView *> *filterHeaders;
static void paintFilter(UIView *header, UIView *heading) {
    static char key;
    UIView *paint = objc_getAssociatedObject(header, &key);
    if (!heading) {
        if (paint) {
            [paint removeFromSuperview];
            objc_setAssociatedObject(header, &key, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            [filterHeaders removeObject:header];
        }
        return;
    }
    if (!paint) {
        paint = [[UIImageView alloc] initWithFrame:heading.bounds];
        paint.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        paint.isAccessibilityElement = NO;
        objc_setAssociatedObject(header, &key, paint, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [filterHeaders addObject:header];
    }
    if (paint.superview != heading) {
        paint.frame = heading.bounds;
        [heading insertSubview:paint atIndex:0];
    }
    UIColor *color = SGRAlbumFieldColor(heading);
    if (![paint.backgroundColor isEqual:color]) paint.backgroundColor = color;
}

%hook _TtC12Element_List21SupplementaryItemView
- (void)layoutSubviews {
    %orig;
    UIView *view = (UIView *)self;
    BOOL page = isPageCell(view);
    if (page) SGRClearCellPaint(view);
    paintFilter(view, page ? SGRFindByIdentifier(view, @"Components.UI.SortAndFilterHeading", NULL) : nil);
}
%end

%ctor {
    // Registered whatever the switch says: the flag rows elsewhere lock to these while it is on.
    SGRedesignForceFlags(@"album", @{
        // More stays in Spotify's own header row, blanked with the rest of the column, and the redesign pins
        // its own glass ⋯ over the page (Kit/SGRActionRow.h). In the navigation bar -- which this flag is
        // Spotify's own way of putting it, and which the redesign forced until 2026-09-20 -- it was gone as
        // soon as the page was scrolled (the playlist's tree caught the bar's trailing slot empty,
        // trees/continuous/1.txt, issue #57).
        @"ios-album-albumfeatureproperties-impl.context_menu_in_navigation_bar_enabled": @NO,
        @"ios-album-albumfeatureproperties-impl.share_in_action_row_enabled": @NO,
        // A row is a title and its artists. The video badge is neither.
        @"ios-creativeworkcommons-retrievalrow-impl.track_video_indicator_enabled": @NO,
        // On the album page Spotify's cover square is always concealed, the redesign drawing its own; on the playlist
        // page it is too unless Full bleed covers is off, and then it stays square and still, as in the Music app.
        @"ios-creativeworkcommons-cover-art-tilt-configuration-kit.album_playlist_and_podcast_pages_enabled": @NO,
    });
    if (!SGRedesignedUI()) return;
    %init;
    filterHeaders = [NSHashTable weakObjectsHashTable];
    [NSNotificationCenter.defaultCenter addObserverForName:SGRFieldColorDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        for (UIView *header in filterHeaders.allObjects)
            if (SGRPageFieldOn(header, &kFieldKey) == note.object)
                paintFilter(header, SGRFindByIdentifier(header, @"Components.UI.SortAndFilterHeading", NULL));
    }];
    SGRequireClasses(@[
        @"_TtC28CreativeWorkPlatform_PageKit24CreativeWorkTemplateView",
        @"_TtC32CreativeWorkPlatform_TemplateKit28CreativeWorkTemplateListView",
        @"_TtC12Element_List18CollectionViewCell",
        @"_TtC12Element_List21SupplementaryItemView",
    ]);
}
