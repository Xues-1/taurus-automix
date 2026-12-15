#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Shared/LocalFiles/LocalFiles.h"
#import "Shared/ContextMenu/MenuLayout.h"
#import "Shared/ContextMenu/SheetMenu.h"
#import "PlayerState.h"
#import "SongMenuHeader.h"
#import "SongMenuAlbum.h"

@interface SGSongMenuModel : NSObject
@property(nonatomic, readonly) NSString *uri, *album;
+ (void)record:(NSArray *)actions uri:(NSString *)uri album:(NSString *)album;
+ (instancetype)model:(id)sheet;
@end

@interface SGSongHeader : NSObject
@property(nonatomic, copy) NSString *uri, *album;
@property(nonatomic, weak) UILabel *label;
@property(nonatomic, strong) SGSongMenuAlbum *lookup;
@end
@implementation SGSongHeader
@end

static char kSheetHeader;

static void remember(id actions, id uri, id album, id metadata) {
    if (![actions isKindOfClass:NSArray.class]) return;
    NSString *name = SGSongMenuText(album);
    if (!name && [metadata isKindOfClass:NSDictionary.class]) name = SGSongMenuText(metadata[@"album_title"]);
    [SGSongMenuModel record:actions uri:SGURIString(uri) album:name];
}

%hook _TtC37ContextMenu_PlatformLegacyAdapterImpl16PresenterFactory
- (id)contextMenuPresenterForTrackWithTrackURI:(id)uri trackName:(id)name trackMetadata:(id)metadata playable:(BOOL)playable imageURL:(id)image artists:(id)artists albumName:(id)album albumURI:(id)albumURI viewURI:(id)view contextSourceURI:(id)source metadataTitle:(id)title logContext:(id)log options:(id)options actions:(id)actions {
    remember(actions, uri, album, metadata);
    return %orig;
}
- (id)contextMenuPresenterForHeaderImageURL:(id)image headerImagePlaceholder:(id)placeholder imageStyle:(NSInteger)style title:(id)title subtitle:(id)subtitle metadataTitle:(id)metadata actions:(id)actions entityURL:(id)uri options:(id)options {
    remember(actions, uri, nil, nil);
    return %orig;
}
%end

static void detach(UIViewController *sheet) {
    SGSongHeader *old = objc_getAssociatedObject(sheet, &kSheetHeader);
    [old.lookup cancel];
    old.lookup = nil;
    objc_setAssociatedObject(sheet, &kSheetHeader, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static NSString *sheetKey(NSString *uri) {
    if (SGSongMenuTrack(uri)) return SGKeyTrackMenuLayout;
    if (!SGNativeUI()) return nil;
    if (SGSpotifyValidURI(uri, @"album")) return SGKeyNativeAlbumMenuLayout;
    if (SGSpotifyValidURI(uri, @"playlist")) return SGKeyNativePlaylistMenuLayout;
    return nil;
}

static BOOL needsDiscovery(UIViewController *sheet, UITableView *table) {
    return table && !SGSheetMenuRead(table);
}

static void update(UIViewController *sheet) {
    if (!sheet.viewIfLoaded.window) return;
    UITableView *table = SGTableIn(sheet.view, 6);
    BOOL discover = needsDiscovery(sheet, table);
    BOOL showAlbum = SGHidden(SGKeySongMenuAlbum);
    if (!discover && !showAlbum) return;
    SGSongMenuModel *model = [SGSongMenuModel model:sheet];
    NSString *key = discover ? sheetKey(model.uri) : nil;
    if (key) SGSheetMenuUpdate(table, key);
    if (!showAlbum) return;
    UIView *root = nil;
    UILabel *label = SGSongMenuArtistLabel(sheet.view, &root);
    NSString *uri = label.text.length ? model.uri : nil;
    SGSongHeader *active = objc_getAssociatedObject(sheet, &kSheetHeader);
    if (active && (active.label != label || ![active.uri isEqual:uri])) {
        detach(sheet);
        active = nil;
    }
    if (!SGSongMenuTrack(uri)) return;
    if (!active) {
        active = [SGSongHeader new];
        active.uri = uri;
        active.label = label;
        objc_setAssociatedObject(sheet, &kSheetHeader, active, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    NSString *album = SGSongMenuText(model.album) ?: active.album;
    if (SGLocalFileIs(uri)) album = SGSongMenuText(SGLocalFileInfo(uri)[@"album"]) ?: album;
    if (!album) {
        SPTPlayerTrack *track = SGPlayerState().track;
        if ([SGSongMenuCanonicalURI(SGURIString(track.URI)) isEqual:uri]) {
            NSDictionary *metadata = track.metadata;
            if ([metadata isKindOfClass:NSDictionary.class]) album = SGSongMenuText(metadata[@"album_title"]);
        }
    }
    if (!album && !active.lookup && !SGLocalFileIs(uri)) {
        active.lookup = [SGSongMenuAlbum new];
        __weak UIViewController *weakSheet = sheet;
        __weak SGSongHeader *weakHeader = active;
        [active.lookup load:uri completion:^(NSString *name) {
            UIViewController *live = weakSheet;
            SGSongHeader *header = weakHeader;
            if (!live || !header || objc_getAssociatedObject(live, &kSheetHeader) != header) return;
            header.album = name;
            update(live);
        }];
        return;
    }
    SGSongMenuShowAlbum(root, label, album);
}

%hook _TtC24ContextMenu_InternalImpl25ContextMenuViewController
- (void)viewDidLayoutSubviews {
    %orig;
    update((UIViewController *)self);
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    update((UIViewController *)self);
}
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    UIViewController *sheet = (UIViewController *)self;
    SGSheetMenuDidDisappear(SGTableIn(sheet.viewIfLoaded, 6));
    detach(sheet);
}
%end

// The controller can finish appearing before the asynchronous item factories
// populate tableBinder. Revisit the header when Spotify installs those rows.
%hook _TtC24ContextMenu_InternalImplP33_8435B466A27588C97AB8E35FE583992A20ContextMenuTableView
- (void)reloadData {
    UITableView *table = (UITableView *)self;
    BOOL external = SGSheetMenuWillReload(table);
    %orig;
    if (!external) return;
    for (UIResponder *owner = table.nextResponder; owner; owner = owner.nextResponder) {
        if ([owner isKindOfClass:UIViewController.class]) {
            UIViewController *sheet = (UIViewController *)owner;
            if (!sheet.viewIfLoaded.window) return;
            if (SGHidden(SGKeySongMenuAlbum) || needsDiscovery(sheet, table)) [sheet.viewIfLoaded setNeedsLayout];
            break;
        }
    }
}
%end
