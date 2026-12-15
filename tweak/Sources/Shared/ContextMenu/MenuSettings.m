#import "MenuSettings.h"
#import "MenuLayout.h"
#import "Core/SGLocalize.h"
#import "Settings/SGPage.h"
#import "Settings/SGPageStyle.h"

@interface SGRMenuPage : SGPage
@property (nonatomic, copy) NSString *layoutKey;
@end

@implementation SGRMenuPage {
    NSArray<NSMutableArray<NSString *> *> *_sections;
    NSDictionary<NSString *, NSString *> *_titles;
    NSDictionary<NSString *, NSString *> *_spotifyTitles;
}

- (void)loadLayout {
    NSMutableDictionary *titles = [NSMutableDictionary dictionary];
    SGRMenuLayout *layout = SGRMenuEditorLayout(self.layoutKey, titles);
    _spotifyTitles = titles;
    _sections = SGMenuHasMore(self.layoutKey)
        ? @[[layout[@"main"] mutableCopy], [layout[@"more"] mutableCopy], [layout[@"hidden"] mutableCopy]]
        : @[[layout[@"main"] mutableCopy], [layout[@"hidden"] mutableCopy]];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:SGL(@"menu.reset", @"Reset to default")
        style:UIBarButtonItemStylePlain target:self action:@selector(reset)];
    self.tableView.allowsSelectionDuringEditing = YES;
    _titles = @{
        @"save": SGL(@"player.menu.add.save", @"Save to Your Library"),
        @"hide": SGL(@"menu.hide", @"Hide song"),
        @"chapters": SGL(@"menu.chapters", @"Chapters"),
        @"spotify": SGL(@"menu.spotify", @"Spotify options"),
        SGRMenuBulkTranslate: SGL(@"bulk.title", @"Translate Lyrics in Bulk"),
        @"sound": SGL(@"settings.player.sound_menu", @"Speed, Pitch & Reverb"),
        @"audioEffects": SGL(@"settings.main.audio_effects.title", @"Audio effects"),
        @"songCard": SGL(@"settings.player.song_card.menu", @"Share Song Card"),
        @"blockSong": SGL(@"settings.songblock.block", @"Block This Song"),
        @"lyricsPiP": SGL(@"menu.lyrics_pip", @"Lyrics Picture in Picture"),
        @"queue": SGL(@"settings.player.queue.menu", @"Playing Next"),
        @"lyricsSearch": SGL(@"settings.lyricstools.player.search", @"Search Lyrics"),
        @"lyricsStyle": SGL(@"settings.lyricsstyle.menu", @"Lyrics Style"),
        @"background": SGL(@"settings.player.background.a11y", @"Background"),
        @"lyricsSource": SGL(@"settings.lyricssources.pick.menu", @"Lyrics Source")
    };
    [self loadLayout];
    [self setEditing:YES animated:NO];
    [self.tableView reloadData];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    SGInsetForBars(self.tableView);
}

- (void)reset {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:self.layoutKey];
    [self loadLayout];
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)table { return _sections.count; }

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section { return _sections[section].count; }

- (UIView *)tableView:(UITableView *)table viewForHeaderInSection:(NSInteger)section {
    return SGSectionHeader(table, !section ? SGL(@"menu.main", @"Main menu") :
        section == _sections.count - 1 ? SGL(@"menu.hidden", @"Hidden") : SGL(@"menu.more", @"More"));
}

- (CGFloat)tableView:(UITableView *)table heightForHeaderInSection:(NSInteger)section { return SGSectionHeaderHeight(); }

- (NSString *)tableView:(UITableView *)table titleForFooterInSection:(NSInteger)section {
    if (!section) return SGMenuHasMore(self.layoutKey)
        ? SGL(@"menu.edit_hint", @"Tap to move an item from Main menu to More, then Hidden, then back. Drag to reorder or move between sections.")
        : SGL(@"menu.sheet_hint", @"Tap to hide or restore an item. Drag to reorder. If no items remain, the original menu is shown.");
    if (section != 1 || _spotifyTitles.count) return nil;
    if ([self.layoutKey isEqual:SGRKeyAlbumMenuLayout] || [self.layoutKey isEqual:SGKeyNativeAlbumMenuLayout])
        return SGL(@"menu.album_discover_hint", @"Open the ⋯ menu on an album to list its Spotify options here.");
    if ([self.layoutKey isEqual:SGRKeyPlaylistMenuLayout] || [self.layoutKey isEqual:SGKeyNativePlaylistMenuLayout])
        return SGL(@"menu.playlist_discover_hint", @"Open the ⋯ menu on a playlist to list its Spotify options here.");
    if ([self.layoutKey isEqual:SGKeyTrackMenuLayout])
        return SGL(@"menu.track_discover_hint", @"Open ⋯ next to a track in an album or playlist to list its options here.");
    return SGL(@"menu.spotify_discover_hint", @"Open the ⋯ menu on a song once to list individual Spotify options here.");
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = SGDequeueCell(table, @"menuItem");
    NSString *key = _sections[path.section][path.row];
    NSString *title = _spotifyTitles[key] ?: _titles[key];
    if (_spotifyTitles.count && [key isEqual:@"spotify"]) title = SGL(@"menu.spotify_other", @"Other Spotify options");
    BOOL fixed = [key isEqual:@"spotify"];
    NSString *symbol = path.section == _sections.count - 1 ? @"plus.circle" :
        !path.section && SGMenuHasMore(self.layoutKey) ? @"ellipsis.circle" : fixed ? @"arrow.up.arrow.down" : @"eye.slash";
    SGFillCell(cell, title, nil, nil, symbol);
    cell.showsReorderControl = YES;
    cell.accessibilityTraits |= UIAccessibilityTraitButton;
    return cell;
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)table editingStyleForRowAtIndexPath:(NSIndexPath *)path {
    return UITableViewCellEditingStyleNone;
}

- (BOOL)tableView:(UITableView *)table shouldIndentWhileEditingRowAtIndexPath:(NSIndexPath *)path { return NO; }

- (void)moveItem:(NSIndexPath *)from to:(NSIndexPath *)to {
    NSString *item = _sections[from.section][from.row];
    [_sections[from.section] removeObjectAtIndex:from.row];
    [_sections[to.section] insertObject:item atIndex:to.row];
    [NSUserDefaults.standardUserDefaults setObject:@{@"main": _sections[0], @"more": SGMenuHasMore(self.layoutKey) ? _sections[1] : @[],
                                                    @"hidden": _sections.lastObject} forKey:self.layoutKey];
}

- (NSIndexPath *)tableView:(UITableView *)table targetIndexPathForMoveFromRowAtIndexPath:(NSIndexPath *)from
       toProposedIndexPath:(NSIndexPath *)to {
    return to.section == _sections.count - 1 && [_sections[from.section][from.row] isEqual:@"spotify"] ? from : to;
}

- (void)tableView:(UITableView *)table moveRowAtIndexPath:(NSIndexPath *)from toIndexPath:(NSIndexPath *)to {
    [self moveItem:from to:to];
    if (from.section != to.section) dispatch_async(dispatch_get_main_queue(), ^{ [table reloadData]; });
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:NO];
    NSUInteger destinations = _sections.count - ([_sections[path.section][path.row] isEqual:@"spotify"] ? 1 : 0);
    NSInteger section = (path.section + 1) % destinations;
    if (section == path.section) return;
    NSIndexPath *to = [NSIndexPath indexPathForRow:_sections[section].count inSection:section];
    [self moveItem:path to:to];
    [table reloadData];
    [table scrollToRowAtIndexPath:to atScrollPosition:UITableViewScrollPositionNone animated:YES];
}
@end

UIViewController *SGRMenuSettingsPage(NSString *layoutKey, NSString *title) {
    SGRMenuPage *page = [[SGRMenuPage alloc] initWithStyle:UITableViewStyleInsetGrouped];
    page.layoutKey = layoutKey;
    page.title = title;
    return page;
}
