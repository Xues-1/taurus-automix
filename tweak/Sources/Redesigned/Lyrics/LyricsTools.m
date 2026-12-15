#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "Settings/SGPageStyle.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "Headers/SPTPlayer.h"
#import "LyricsTools.h"

static NSHashTable *sg_awakeHolders;

BOOL SGRLyricsKeepAwakeOn(void) {
    return SGFlag(SGRKeyLyricsKeepAwake, NO);
}

void SGRLyricsHoldAwake(id holder, BOOL hold) {
    if (!holder) return;
    if (!sg_awakeHolders) sg_awakeHolders = [NSHashTable weakObjectsHashTable];
    if (hold && SGRLyricsKeepAwakeOn()) [sg_awakeHolders addObject:holder];
    else [sg_awakeHolders removeObject:holder];
    UIApplication.sharedApplication.idleTimerDisabled = (sg_awakeHolders.count > 0);
}

SGModRow *SGRLyricsKeepAwakeRow(void) {
    SGModRow *row = SGOptionRow(@"Keep screen on", @"Prevent auto-lock while lyrics are shown", SGRKeyLyricsKeepAwake);
    row.changed = ^(BOOL on) {
        if (!on) {
            [sg_awakeHolders removeAllObjects];
            UIApplication.sharedApplication.idleTimerDisabled = NO;
        }
    };
    return SGWithSymbol(row, @"sun.max");
}

SGModRow *SGRLyricsFullRateRow(void) {
    return SGWithSymbol(SGOptionRow(@"Full-rate lyrics", @"Render lyrics at the display's maximum frame rate", SGRKeyLyricsFullRate), @"gauge.with.needle");
}

NSString *SGRLyricsSyncSummary(NSString *trackID) {
    NSInteger offset = trackID.length ? SGLyricsTrackOffsetMs(trackID) : 0;
    if (offset == 0) return nil;
    return [NSString stringWithFormat:@"%+ld ms", (long)offset];
}

void SGRShowLyricsSync(NSString *trackID) {
    if (!trackID.length) return;
    UIViewController *top = SGTopController();
    if (!top) return;
    NSInteger current = SGLyricsTrackOffsetMs(trackID);
    NSString *msg = [NSString stringWithFormat:@"Current offset: %+ld ms\n(Global delay: %ld ms)", (long)current, (long)SGKaraokeDelayMs()];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Sync Lyrics" message:msg preferredStyle:UIAlertControllerStyleActionSheet];
    void (^shift)(NSString *, NSInteger) = ^(NSString *title, NSInteger delta) {
        [alert addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            SGLyricsSetTrackOffsetMs(trackID, current + delta);
        }]];
    };
    shift(@"Earlier 250 ms (-250 ms)", -250);
    shift(@"Earlier 50 ms (-50 ms)", -50);
    shift(@"Later 50 ms (+50 ms)", 50);
    shift(@"Later 250 ms (+250 ms)", 250);
    if (current != 0) {
        [alert addAction:[UIAlertAction actionWithTitle:@"Reset Offset (0 ms)" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
            SGLyricsSetTrackOffsetMs(trackID, 0);
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:@"Done" style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Manual Lyrics Search (LRCLIB + ALSong)

@interface SGRLyricsSearchVC : UITableViewController <UISearchBarDelegate>
- (instancetype)initWithTrack:(NSString *)trackID;
@end

@implementation SGRLyricsSearchVC {
    NSString *_trackID;
    UISegmentedControl *_catalog;
    UISearchBar *_searchBar;
    NSArray<NSDictionary *> *_results;
    BOOL _loading;
}

- (instancetype)initWithTrack:(NSString *)trackID {
    if (!(self = [super initWithStyle:UITableViewStyleInsetGrouped])) return nil;
    _trackID = [trackID copy];
    self.title = @"Search Lyrics";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(dismissSelf)];
    _catalog = [[UISegmentedControl alloc] initWithItems:@[@"LRCLIB", @"ALSong"]];
    _catalog.selectedSegmentIndex = 0;
    [_catalog addTarget:self action:@selector(runSearch) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = _catalog;

    _searchBar = [[UISearchBar alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 52)];
    _searchBar.delegate = self;
    _searchBar.placeholder = @"Title or artist";
    SPTPlayerTrack *track = _trackID.length ? SGKaraokeTrackFor(_trackID) : nil;
    if (track.trackTitle.length) {
        NSString *t = SGLyricsSimplifiedTitle(track.trackTitle);
        _searchBar.text = track.artistName.length ? [NSString stringWithFormat:@"%@ %@", t, track.artistName] : t;
    }
    self.tableView.tableHeaderView = _searchBar;
    [self runSearch];
}

- (void)dismissSelf { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)searchBarSearchButtonClicked:(UISearchBar *)searchBar { [searchBar resignFirstResponder]; [self runSearch]; }

- (void)runSearch {
    NSString *q = [_searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!q.length) return;
    _loading = YES;
    _results = @[];
    [self.tableView reloadData];
    SPTPlayerTrack *track = _trackID.length ? SGKaraokeTrackFor(_trackID) : nil;
    NSString *title = q;
    NSString *artist = @"";
    if (track.trackTitle.length && [q containsString:SGLyricsSimplifiedTitle(track.trackTitle)]) {
        title = SGLyricsSimplifiedTitle(track.trackTitle);
        artist = track.artistName ?: @"";
    }
    __weak typeof(self) weakSelf = self;
    void (^finish)(NSArray<NSDictionary *> *) = ^(NSArray<NSDictionary *> *recs) {
        typeof(self) me = weakSelf;
        if (!me) return;
        me->_loading = NO;
        me->_results = recs ?: @[];
        [me.tableView reloadData];
    };
    if (_catalog.selectedSegmentIndex == 1) SGAlsongSearch(title, artist, finish);
    else SGLrcLibSearch(title, artist, 0, finish);
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    return _loading || !_results.count ? 1 : (NSInteger)_results.count;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"res"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"res"];
    if (_loading) {
        cell.textLabel.text = @"Searching…";
        cell.detailTextLabel.text = nil;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    if (!_results.count) {
        cell.textLabel.text = @"No results";
        cell.detailTextLabel.text = @"Try editing the search query";
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        return cell;
    }
    NSDictionary *rec = _results[(NSUInteger)indexPath.row];
    cell.textLabel.text = rec[@"trackName"] ?: @"Unknown";
    NSString *artist = rec[@"artistName"] ?: @"";
    NSString *album = rec[@"albumName"] ?: @"";
    BOOL synced = [rec[@"syncedLyrics"] isKindOfClass:NSString.class] && [rec[@"syncedLyrics"] length] > 0;
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%@%@%@", artist, album.length ? [@" · " stringByAppendingString:album] : @"", synced ? @" · Synced" : @""];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tv deselectRowAtIndexPath:indexPath animated:YES];
    if (_loading || !_results.count) return;
    NSDictionary *rec = _results[(NSUInteger)indexPath.row];
    __weak typeof(self) weakSelf = self;
    void (^applyResult)(SGLyricsResult *) = ^(SGLyricsResult *res) {
        typeof(self) me = weakSelf;
        if (!me || !res.karaokeLines.count) return;
        SGKaraokeKeepLines(me->_trackID, res.karaokeLines);
        [me dismissSelf];
    };
    if ([rec[@"source"] isEqualToString:@"alsong"]) {
        SGAlsongFetchByID(rec[@"id"], applyResult);
    } else {
        NSString *lrc = [rec[@"syncedLyrics"] isKindOfClass:NSString.class] ? rec[@"syncedLyrics"] : nil;
        if (lrc.length) {
            applyResult(SGLyricsLRCResult(lrc));
        } else if ([rec[@"plainLyrics"] isKindOfClass:NSString.class]) {
            NSArray<NSString *> *rows = [(NSString *)rec[@"plainLyrics"] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
            NSArray<SGKaraokeLine *> *lines = SGKaraokeStaticLines(rows);
            if (lines.count) {
                SGKaraokeKeepLines(_trackID, lines);
                [self dismissSelf];
            }
        }
    }
}
@end

void SGRShowLyricsSearch(NSString *trackID) {
    if (!trackID.length) return;
    UIViewController *top = SGTopController();
    if (!top) return;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[[SGRLyricsSearchVC alloc] initWithTrack:trackID]];
    [top presentViewController:nav animated:YES completion:nil];
}

UIAction *SGRLyricsSearchAction(NSString *trackID) {
    if (!trackID.length) return nil;
    return [UIAction actionWithTitle:@"Search Lyrics" image:[UIImage systemImageNamed:@"magnifyingglass"] identifier:nil handler:^(UIAction *action) {
        SGRShowLyricsSearch(trackID);
    }];
}

#pragma mark - Line-by-line Lyrics Editor & Persistent Save

static NSURL *lyricsEditURL(NSString *trackID) {
    NSURL *appSupport = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *dir = [[appSupport URLByAppendingPathComponent:@"spoti.pw" isDirectory:YES] URLByAppendingPathComponent:@"LyricsEdits" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@.json", trackID]];
}

@interface SGRLyricsEditorVC : UITableViewController
- (instancetype)initWithTrack:(NSString *)trackID lines:(NSArray<SGKaraokeLine *> *)lines;
@end

@implementation SGRLyricsEditorVC {
    NSString *_trackID;
    NSMutableArray<SGKaraokeLine *> *_lines;
}

- (instancetype)initWithTrack:(NSString *)trackID lines:(NSArray<SGKaraokeLine *> *)lines {
    if (!(self = [super initWithStyle:UITableViewStyleInsetGrouped])) return nil;
    _trackID = [trackID copy];
    _lines = [NSMutableArray arrayWithCapacity:lines.count];
    for (SGKaraokeLine *line in lines) [_lines addObject:[line copy]];
    self.title = @"Edit Lyrics";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancelEdit)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemSave target:self action:@selector(saveEdit)];
}

- (void)cancelEdit { [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)saveEdit {
    NSMutableArray *serialized = [NSMutableArray arrayWithCapacity:_lines.count];
    for (SGKaraokeLine *line in _lines) {
        [serialized addObject:@{
            @"start": @(line.start),
            @"end": @(line.end),
            @"text": SGKaraokeLineText(line) ?: @"",
        }];
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:serialized options:0 error:nil];
    if (data) [data writeToURL:lyricsEditURL(_trackID) atomically:YES];
    SGKaraokeKeepLines(_trackID, _lines);
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section { return (NSInteger)_lines.count; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"line"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"line"];
    SGKaraokeLine *line = _lines[(NSUInteger)indexPath.row];
    cell.textLabel.text = SGKaraokeLineText(line) ?: @"";
    cell.textLabel.numberOfLines = 0;
    NSInteger sec = line.start / 1000;
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%02ld:%02ld.%02ld", (long)(sec / 60), (long)(sec % 60), (long)((line.start % 1000) / 10)];
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tv deselectRowAtIndexPath:indexPath animated:YES];
    SGKaraokeLine *line = _lines[(NSUInteger)indexPath.row];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Edit Line" message:nil preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) {
        tf.text = SGKaraokeLineText(line);
        tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *edited = alert.textFields.firstObject.text ?: @"";
        SGKaraokeWord *w = [SGKaraokeWord new];
        w.text = edited;
        w.start = line.start;
        w.end = line.end;
        line.words = @[w];
        line.timing = SGKaraokeTimingLine;
        [weakSelf.tableView reloadRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationAutomatic];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}
@end

void SGRShowLyricsEditor(NSString *trackID) {
    if (!trackID.length) return;
    NSArray<SGKaraokeLine *> *lines = SGKaraokeLinesForTrack(trackID);
    if (!lines.count) return;
    UIViewController *top = SGTopController();
    if (!top) return;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:[[SGRLyricsEditorVC alloc] initWithTrack:trackID lines:lines]];
    [top presentViewController:nav animated:YES completion:nil];
}
