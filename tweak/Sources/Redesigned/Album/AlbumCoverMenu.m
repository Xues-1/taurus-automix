// What a hold on the album's cover offers (Shared/AnimatedArtwork/SGAlbumCovers.h): Automatic, another edition's
// animated cover, a picture or a clip from Photos, and removing the choice. The menu is made when it opens, for the
// album URI the hero had then; every item, the sheet and the picker it opens keep that URI, whatever page is shown
// by the time they answer.
#import <objc/message.h>
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRTokens.h"
#import "Shared/AnimatedArtwork/SGAlbumCovers.h"
#import "Shared/SpotifyMetadata/SGSpotifyAlbumIdentity.h"
#import "Album.h"
#import "Redesigned/ContextMenu/SGRDropdownController.h"

// A touch target's side: the finger's place the menu grows from, and Cancel's least height.
static const CGFloat kTouchTarget = 44;
static const CGFloat kEditionArtworkSide = 56;
// The progress sheet: its height, and the room around its content.
static const CGFloat kProgressSheetHeight = 200, kProgressMargin = 24, kProgressGap = 16;

static BOOL cancelled(NSError *error) {
    return [error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSUserCancelledError;
}

// A choice that did not go through, in the mod's alert: why, with the cover left as it was.
static void showFailure(NSError *error) {
    if (cancelled(error)) return;
    NSString *reason = error.localizedDescription;
    if ([error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorResourceUnavailable)
        reason = SGL(@"settings.album.cover_choice.unavailable", @"This edition's animated cover can't be played right now.");
    else if ([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFeatureUnsupportedError)
        reason = SGL(@"settings.album.cover_choice.unsupported", @"Choose a picture or a video.");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"settings.album.cover_choice.failed", @"Cover not changed")
                                                                   message:reason preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"common.ok", @"OK") style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

static void chosen(void) {
    [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
}

static void removeChoice(NSString *uri) {
    NSError *error = nil;
    if (!SGAlbumCoverRemove(uri, &error)) showFailure(error);
}

#pragma mark - Other editions

typedef NS_ENUM(NSInteger, SGRCoverEditionsState) {
    SGRCoverEditionsLoading,
    SGRCoverEditionsDone,
    SGRCoverEditionsFailed,
};

@interface SGRCoverEditionsSheet : UITableViewController <UIAdaptivePresentationControllerDelegate>
- (instancetype)initWithAlbum:(NSString *)uri artist:(NSString *)artist title:(NSString *)album edit:(SGAlbumCoverEdit *)edit;
@end

@implementation SGRCoverEditionsSheet {
    NSString *_uri, *_artist, *_album;
    NSDictionary *_choice;
    // The edit a pick goes through: begun before the lookup, and again for a pick after one that did not go through.
    SGAlbumCoverEdit *_edit;
    NSArray<NSDictionary *> *_rows;
    SGRCoverEditionsState _state;
    NSUInteger _asked;            // counts the lookups, so a late answer to an earlier one is dropped
    NSDictionary *_picking;       // the row whose cover is being made sure of, nil between picks
    NSMutableDictionary<NSString *, UIImage *> *_artwork;
    NSMutableDictionary<NSString *, NSURLSessionDataTask *> *_fetches;
}

- (instancetype)initWithAlbum:(NSString *)uri artist:(NSString *)artist title:(NSString *)album edit:(SGAlbumCoverEdit *)edit {
    if (!(self = [super initWithStyle:UITableViewStyleInsetGrouped])) return nil;
    _uri = [uri copy];
    _artist = [artist copy];
    _album = [album copy];
    _edit = edit;
    _choice = SGAlbumCoverChoice(uri, NULL);
    _artwork = [NSMutableDictionary dictionary];
    _fetches = [NSMutableDictionary dictionary];
    self.title = SGL(@"settings.album.cover_choice.editions.title", @"Other editions");
    return self;
}

- (void)dealloc {
    for (NSURLSessionDataTask *task in _fetches.allValues) [task cancel];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose
                                                                                         target:self action:@selector(close)];
    if (@available(iOS 26.0, *)) self.tableView.backgroundColor = UIColor.clearColor;
    [self lookUp];
}

- (void)abandon {
    [_edit cancel];
    _edit = nil;
}

- (void)close {
    [self abandon];
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentation {
    [self abandon];
}

- (void)lookUp {
    NSUInteger asked = ++_asked;
    _state = SGRCoverEditionsLoading;
    [self.tableView reloadData];
    __weak SGRCoverEditionsSheet *weakSelf = self;
    SGAlbumCoverEditions(_artist, _album, ^(NSArray<NSDictionary *> *rows) {
        SGRCoverEditionsSheet *me = weakSelf;
        if (!me || asked != me->_asked) return;
        me->_rows = rows;
        me->_state = rows ? SGRCoverEditionsDone : SGRCoverEditionsFailed;
        [me.tableView reloadData];
        UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification,
            !rows ? SGL(@"settings.album.cover_choice.editions.failed", @"Couldn't look up editions")
            : rows.count == 1 ? SGL(@"settings.album.cover_choice.editions.found_one", @"1 edition")
            : rows.count ? [NSString stringWithFormat:SGL(@"settings.album.cover_choice.editions.found", @"%lu editions"), (unsigned long)rows.count]
            : SGL(@"settings.album.cover_choice.editions.empty", @"No other editions"));
    });
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    if (_state == SGRCoverEditionsLoading) return 1;
    if (_state == SGRCoverEditionsFailed) return 2;
    return MAX(1, (NSInteger)_rows.count);
}

- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section {
    return SGL(@"settings.album.cover_choice.editions.footer", @"Releases on Apple Music by the same artist, with the same title and an animated cover.");
}

- (BOOL)isChosen:(NSDictionary *)row {
    return [_choice[@"kind"] isEqual:@"edition"] && [_choice[@"id"] isEqual:row[@"id"]] && [_choice[@"storefront"] isEqual:row[@"storefront"]];
}

- (NSString *)detailOf:(NSDictionary *)row {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if ([row[@"year"] length]) [parts addObject:row[@"year"]];
    NSUInteger tracks = [row[@"trackCount"] unsignedIntegerValue];
    if (tracks == 1) [parts addObject:SGL(@"settings.album.queue.one_song", @"1 song")];
    else if (tracks) [parts addObject:[NSString stringWithFormat:SGL(@"settings.album.queue.songs_format", @"%lu songs"), (unsigned long)tracks]];
    return [parts componentsJoinedByString:@" · "];
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    cell.tintColor = SGRAccent();
    UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
    content.textProperties.color = SGRPrimary();
    content.secondaryTextProperties.color = SGRSecondary();
    if (_state == SGRCoverEditionsLoading) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
        content = [UIListContentConfiguration cellConfiguration];
        content.text = SGL(@"settings.album.cover_choice.editions.loading", @"Looking up editions…");
        content.textProperties.color = SGRSecondary();
        cell.contentConfiguration = content;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (_state == SGRCoverEditionsFailed && path.row == 1) {
        content = [UIListContentConfiguration cellConfiguration];
        content.text = SGL(@"settings.album.cover_choice.editions.retry", @"Try again");
        content.textProperties.color = SGRAccent();
        cell.contentConfiguration = content;
        cell.accessibilityTraits = UIAccessibilityTraitButton;
        return cell;
    }
    if (_state == SGRCoverEditionsFailed || !_rows.count) {
        BOOL failed = _state == SGRCoverEditionsFailed;
        content.text = failed ? SGL(@"settings.album.cover_choice.editions.failed", @"Couldn't look up editions")
                              : SGL(@"settings.album.cover_choice.editions.empty", @"No other editions");
        content.secondaryText = failed ? SGL(@"settings.album.cover_choice.editions.failed.hint", @"Check your connection.")
                                       : SGL(@"settings.album.cover_choice.editions.empty.hint", @"Apple Music has no release of this album with an animated cover.");
        cell.contentConfiguration = content;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSDictionary *row = _rows[path.row];
    content.text = row[@"title"];
    content.textProperties.numberOfLines = 2;
    content.secondaryText = [self detailOf:row];
    content.image = _artwork[row[@"id"]] ?: [UIImage systemImageNamed:@"square.stack"];
    content.imageProperties.tintColor = SGRTertiary();
    content.imageProperties.reservedLayoutSize = CGSizeMake(kEditionArtworkSide, kEditionArtworkSide);
    content.imageProperties.maximumSize = CGSizeMake(kEditionArtworkSide, kEditionArtworkSide);
    content.imageProperties.cornerRadius = SGRRadiusThumb;
    cell.contentConfiguration = content;
    [self fetchArtworkOf:row];
    if (_picking == row) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
    } else if ([self isChosen:row]) {
        cell.accessoryType = UITableViewCellAccessoryCheckmark;
        cell.accessibilityTraits |= UIAccessibilityTraitSelected;
    }
    cell.accessibilityTraits |= UIAccessibilityTraitButton;
    return cell;
}

// The still artwork of a row, once; its row is drawn again when it comes.
- (void)fetchArtworkOf:(NSDictionary *)row {
    NSString *identifier = row[@"id"], *template = row[@"artwork"];
    if (_fetches[identifier] || !template.length) return;
    NSString *pixels = @(lround(kEditionArtworkSide * self.traitCollection.displayScale)).stringValue;
    NSURL *url = [NSURL URLWithString:[[template stringByReplacingOccurrencesOfString:@"{w}" withString:pixels]
                                       stringByReplacingOccurrencesOfString:@"{h}" withString:pixels]];
    if (!url) return;
    __weak SGRCoverEditionsSheet *weakSelf = self;
    // Apple Music's artwork goes by the Low Data Mode switch every catalog request of Retrine's follows.
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.allowsConstrainedNetworkAccess = SGFlag(SGKeyMotionLowData, NO);
    NSURLSessionDataTask *task = [NSURLSession.sharedSession dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        UIImage *image = [[UIImage imageWithData:data] imageByPreparingForDisplay];
        if (!image) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            SGRCoverEditionsSheet *me = weakSelf;
            if (!me) return;
            me->_artwork[identifier] = image;
            NSUInteger index = [me->_rows indexOfObject:row];
            if (me->_state == SGRCoverEditionsDone && index != NSNotFound)
                [me.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:index inSection:0]]
                                    withRowAnimation:UITableViewRowAnimationNone];
        });
    }];
    _fetches[identifier] = task;
    [task resume];
}

- (BOOL)tableView:(UITableView *)table shouldHighlightRowAtIndexPath:(NSIndexPath *)path {
    if (_state == SGRCoverEditionsFailed) return path.row == 1;
    return _state == SGRCoverEditionsDone && path.row < (NSInteger)_rows.count && !_picking;
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (_state == SGRCoverEditionsFailed) {
        if (path.row == 1) [self lookUp];
        return;
    }
    if (_state != SGRCoverEditionsDone || path.row >= (NSInteger)_rows.count || _picking) return;
    NSDictionary *row = _rows[path.row];
    _picking = row;
    if (!_edit) _edit = [SGAlbumCoverEdit beginForAlbum:_uri];
    SGAlbumCoverEdit *edit = _edit;
    [table reloadData];
    __weak SGRCoverEditionsSheet *weakSelf = self;
    [edit selectEdition:row done:^(NSError *error) {
        SGRCoverEditionsSheet *me = weakSelf;
        if (!me) return;
        if (me->_edit == edit) me->_edit = nil;
        me->_picking = nil;
        if (!error) {
            chosen();
            [me dismissViewControllerAnimated:YES completion:nil];
            return;
        }
        [me.tableView reloadData];
        showFailure(error);
    }];
}

@end

static void showEditions(NSString *uri, NSString *artist, NSString *album) {
    UIViewController *top = SGTopController();
    if (!top) return;
    SGRCoverEditionsSheet *sheet = [[SGRCoverEditionsSheet alloc] initWithAlbum:uri artist:artist title:album
                                                                           edit:[SGAlbumCoverEdit beginForAlbum:uri]];
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:sheet];
    navigation.modalPresentationStyle = UIModalPresentationPageSheet;
    SGPresentDark(navigation);
    navigation.presentationController.delegate = sheet;
    UISheetPresentationController *presentation = navigation.sheetPresentationController;
    presentation.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
    presentation.prefersGrabberVisible = YES;
    [top presentViewController:navigation animated:YES completion:nil];
}

#pragma mark - Photos

// The picture or clip being made into a cover: its progress, and Cancel. It comes up once the picker is gone and stays
// until the edit answers; an answer that comes while the picker is still up is told once the picker is gone, since
// nothing presented over a picker on its way out is ever seen.
@interface SGRCoverProgressSheet : UIViewController
- (instancetype)initWithEdit:(SGAlbumCoverEdit *)edit;
- (void)pickerGone;
- (void)finish:(NSError *)error;
@end

static char kProgressContext;

@implementation SGRCoverProgressSheet {
    SGAlbumCoverEdit *_edit;
    UIProgressView *_bar;
    BOOL _pickerGone, _finished;
    NSError *_error;
}

- (instancetype)initWithEdit:(SGAlbumCoverEdit *)edit {
    if (!(self = [super initWithNibName:nil bundle:nil])) return nil;
    _edit = edit;
    self.modalInPresentation = YES;
    [edit.progress addObserver:self forKeyPath:@"fractionCompleted" options:0 context:&kProgressContext];
    return self;
}

- (void)dealloc {
    [_edit.progress removeObserver:self forKeyPath:@"fractionCompleted" context:&kProgressContext];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != &kProgressContext) return [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    __weak SGRCoverProgressSheet *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf showProgress]; });
}

- (void)showProgress {
    double fraction = _edit.progress.fractionCompleted;
    [_bar setProgress:fraction animated:YES];
    _bar.accessibilityValue = [NSNumberFormatter localizedStringFromNumber:@(fraction) numberStyle:NSNumberFormatterPercentStyle];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    UILabel *title = [UILabel new];
    title.text = SGL(@"settings.album.cover_choice.preparing", @"Preparing your cover…");
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    title.adjustsFontForContentSizeCategory = YES;
    title.textColor = SGRPrimary();
    title.textAlignment = NSTextAlignmentCenter;
    title.numberOfLines = 0;

    _bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _bar.progressTintColor = SGRAccent();
    _bar.accessibilityLabel = title.text;
    [self showProgress];

    UIButtonConfiguration *config;
    if (@available(iOS 26.0, *)) config = [UIButtonConfiguration glassButtonConfiguration];
    else config = [UIButtonConfiguration grayButtonConfiguration];
    config.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    config.title = SGL(@"common.cancel", @"Cancel");
    UIButton *cancel = [UIButton buttonWithConfiguration:config primaryAction:nil];
    [cancel addTarget:_edit action:@selector(cancel) forControlEvents:UIControlEventTouchUpInside];

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title, _bar, cancel]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = kProgressGap;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:stack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:kProgressMargin],
        [stack.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-kProgressMargin],
        [stack.centerYAnchor constraintEqualToAnchor:safe.centerYAnchor],
        [cancel.heightAnchor constraintGreaterThanOrEqualToConstant:kTouchTarget],
    ]];
}

- (void)report {
    if (_error) showFailure(_error);
    else chosen();
}

- (void)pickerGone {
    _pickerGone = YES;
    if (_finished) {
        [self report];
        return;
    }
    UIViewController *top = SGTopController();
    if (!top) return;
    self.modalPresentationStyle = UIModalPresentationPageSheet;
    SGPresentDark(self);
    UISheetPresentationController *sheet = self.sheetPresentationController;
    sheet.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"progress" resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
        return MIN(kProgressSheetHeight, context.maximumDetentValue);
    }]];
    [top presentViewController:self animated:YES completion:nil];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, SGL(@"settings.album.cover_choice.preparing", @"Preparing your cover…"));
}

- (void)finish:(NSError *)error {
    _finished = YES;
    _error = error;
    if (!_pickerGone) return;
    if (self.presentingViewController) [self dismissViewControllerAnimated:YES completion:^{ [self report]; }];
    else [self report];
}

@end

// The first of the provider's types the import can read, a picture or a movie; nil when it has neither.
static NSString *importType(NSItemProvider *provider) {
    for (NSString *type in provider.registeredTypeIdentifiers) {
        UTType *ut = [UTType typeWithIdentifier:type];
        if ([ut conformsToType:UTTypeMovie] || [ut conformsToType:UTTypeImage]) return type;
    }
    return nil;
}

@interface SGRCoverPhotoPicker : NSObject <PHPickerViewControllerDelegate>
@property (nonatomic, strong) SGAlbumCoverEdit *edit;
@end

static SGRCoverPhotoPicker *sg_photoPicker;   // kept while the picker is up; its delegate is weak

@implementation SGRCoverPhotoPicker
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    SGAlbumCoverEdit *edit = self.edit;
    if (sg_photoPicker == self) sg_photoPicker = nil;
    NSItemProvider *provider = results.firstObject.itemProvider;
    NSString *type = importType(provider);
    if (!type) {
        [edit cancel];
        [picker dismissViewControllerAnimated:YES completion:!provider ? nil : ^{
            showFailure([NSError errorWithDomain:NSCocoaErrorDomain code:NSFeatureUnsupportedError userInfo:nil]);
        }];
        return;
    }
    SGRCoverProgressSheet *progress = [[SGRCoverProgressSheet alloc] initWithEdit:edit];
    [edit importProvider:provider typeIdentifier:type done:^(NSError *error) { [progress finish:error]; }];
    [picker dismissViewControllerAnimated:YES completion:^{ [progress pickerGone]; }];
}
@end

static void pickPhoto(NSString *uri) {
    UIViewController *top = SGTopController();
    if (!top) return;
    SGAlbumCoverEdit *edit = [SGAlbumCoverEdit beginForAlbum:uri];
    PHPickerConfiguration *configuration = [PHPickerConfiguration new];
    configuration.filter = [PHPickerFilter anyFilterMatchingSubfilters:@[PHPickerFilter.imagesFilter, PHPickerFilter.videosFilter]];
    configuration.selectionLimit = 1;
    // Retrine encodes the clip itself; a transcode by Photos first would only add a wait.
    configuration.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCurrent;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    sg_photoPicker = [SGRCoverPhotoPicker new];
    sg_photoPicker.edit = edit;
    picker.delegate = sg_photoPicker;
    SGPresentDark(picker);
    [top presentViewController:picker animated:YES completion:nil];
}

#pragma mark - the menu

UIMenu *SGRAlbumCoverMenu(NSString *albumURI, NSString *artist, NSString *album) {
    if (!SGSpotifyValidURI(albumURI, @"album")) return nil;
    NSString *uri = [albumURI copy], *artistName = [artist copy], *albumName = [album copy];
    NSError *error = nil;
    NSDictionary *choice = SGAlbumCoverChoice(uri, &error);
    // An unreadable choice is not Automatic: nothing is checked, and picking Automatic tries to remove it.
    BOOL automatic = !choice && !error;
    NSString *kind = choice[@"kind"];

    UIAction *automaticItem = [UIAction actionWithTitle:SGL(@"settings.album.cover_choice.automatic", @"Automatic")
                                                  image:[UIImage systemImageNamed:@"sparkles"] identifier:nil handler:^(UIAction *action) {
        if (!automatic) removeChoice(uri);
    }];
    automaticItem.state = automatic ? UIMenuElementStateOn : UIMenuElementStateOff;
    UIAction *editions = [UIAction actionWithTitle:SGL(@"settings.album.cover_choice.editions", @"Other editions…")
                                             image:[UIImage systemImageNamed:@"square.stack"] identifier:nil handler:^(UIAction *action) {
        showEditions(uri, artistName, albumName);
    }];
    editions.state = [kind isEqual:@"edition"] ? UIMenuElementStateOn : UIMenuElementStateOff;
    UIAction *photos = [UIAction actionWithTitle:SGL(@"settings.album.cover_choice.photos", @"Choose from Photos…")
                                           image:[UIImage systemImageNamed:@"photo.on.rectangle"] identifier:nil handler:^(UIAction *action) {
        pickPhoto(uri);
    }];
    photos.state = [kind isEqual:@"photo"] ? UIMenuElementStateOn : UIMenuElementStateOff;
    NSMutableArray<UIMenuElement *> *sections = [NSMutableArray arrayWithObject:
        [UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[automaticItem, editions, photos]]];
    if (choice) {
        UIAction *remove = [UIAction actionWithTitle:SGL(@"settings.album.cover_choice.remove", @"Remove my choice")
                                               image:[UIImage systemImageNamed:@"arrow.uturn.backward"] identifier:nil handler:^(UIAction *action) {
            removeChoice(uri);
        }];
        remove.attributes = UIMenuElementAttributesDestructive;
        [sections addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[remove]]];
    }
    return [UIMenu menuWithTitle:SGL(@"settings.album.cover_viewer.cover", @"Album cover") children:sections];
}

// An invisible button in the hero that only hosts the menu. It takes touches only while the menu is up (UIKit
// presents no menu from a view that takes none), so the hero's tap and the page's scroll see every other touch.
@interface SGRCoverMenuAnchor : UIButton <SGRDropdownSessionSource>
@property (nonatomic) BOOL shown;
@end

@implementation SGRCoverMenuAnchor
- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willDisplayMenuForConfiguration:configuration animator:animator];
    self.shown = YES;
}
- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction willEndForConfiguration:(UIContextMenuConfiguration *)configuration
                      animator:(id<UIContextMenuInteractionAnimating>)animator {
    [super contextMenuInteraction:interaction willEndForConfiguration:configuration animator:animator];
    self.shown = NO;
    self.userInteractionEnabled = NO;
}
@end

BOOL SGRAlbumCoverShowMenu(UIView *host, CGPoint point, NSString *albumURI, NSString *artist, NSString *album) {
    UIMenu *menu = SGRAlbumCoverMenu(albumURI, artist, album);
    if (!menu || !host.window) return NO;
    static char anchorKey;
    SGRCoverMenuAnchor *anchor = objc_getAssociatedObject(host, &anchorKey);
    if (!anchor) {
        anchor = [SGRCoverMenuAnchor buttonWithType:UIButtonTypeCustom];
        anchor.showsMenuAsPrimaryAction = YES;
        anchor.userInteractionEnabled = NO;
        anchor.isAccessibilityElement = NO;
        objc_setAssociatedObject(host, &anchorKey, anchor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [host addSubview:anchor];
    anchor.frame = CGRectMake(point.x - kTouchTarget / 2, point.y - kTouchTarget / 2, kTouchTarget, kTouchTarget);
    anchor.menu = menu;
    anchor.userInteractionEnabled = YES;
    [[UIImpactFeedbackGenerator new] impactOccurred];
    // -performPrimaryAction from iOS 17.4, else the button's menu interaction's private presenter, as the pages' ⋯
    // opens its menu (ContextMenu.x).
    SEL perform = NSSelectorFromString(@"performPrimaryAction"), present = NSSelectorFromString(@"_presentMenuAtLocation:");
    UIContextMenuInteraction *interaction = anchor.contextMenuInteraction;
    if ([anchor respondsToSelector:perform]) ((void (*)(id, SEL))objc_msgSend)(anchor, perform);
    else if ([interaction respondsToSelector:present])
        ((void (*)(id, SEL, CGPoint))objc_msgSend)(interaction, present, CGPointMake(kTouchTarget / 2, kTouchTarget / 2));
    // Both answer before they return; one more turn is given for an OS that answers a moment later.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (anchor.shown) return;
        anchor.userInteractionEnabled = NO;
        SGLog(@"album cover menu: the menu did not come up");
    });
    return YES;
}
