#import "Core/SGCore.h"
#import "AddTabSheet.h"
#import "Links.h"
#import "TabIcons.h"
#import "Settings/SGPage.h"
#import "Settings/SGPageStyle.h"

NSString *const SGTabTitle = @"title";
NSString *const SGTabURI = @"uri";
NSString *const SGTabIcon = @"icon";
NSString *const SGTabIconSet = @"iconSet";

static NSString *const kCompactDetent = @"spotifyglass.addTab.compact";

// The tab being put together, shared by the sheet's three pages.
@interface SGTabDraft : NSObject
@property (nonatomic, copy) NSString *title, *uri, *icon;
@property (nonatomic) BOOL symbols;
// Once an icon is picked, a preset picked after it leaves the icon alone.
@property (nonatomic) BOOL iconChosen;
@end

@implementation SGTabDraft
@end

// What the dispatcher makes of a URI, logged, so a link left out or refused says why. Unknown (the
// dispatcher is not set up yet, or not where 9.1.78 keeps it) lets the link through, as before.
static SGLinkRoute routeOf(NSURL *url, NSString *what) {
    NSString *via = nil;
    SGLinkRoute route = SGSpotifyURIRoute(url, &via);
    SGLog(@"add tab: %@ %@ -> %@", what, url.absoluteString,
          route == SGLinkRouteOpens ? via : route == SGLinkRouteNone ? @"no handler" : @"unknown");
    return route;
}

static NSString *iconSummary(SGTabDraft *draft) {
    return [NSString stringWithFormat:@"%@ · %@", draft.symbols ? @"SF Symbols" : @"Spotify Encore", draft.icon];
}

// An icon at `size`, centered in a box of that size, for the right of a row.
static UIView *previewOf(NSString *name, BOOL symbols, CGFloat size) {
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, size, size)];
    UIView *icon = SGTabIconView(name, symbols, UIColor.whiteColor);
    // Encore's views lay themselves out from constraints; this one is placed by frame.
    icon.translatesAutoresizingMaskIntoConstraints = YES;
    icon.frame = box.bounds;
    if ([icon isKindOfClass:UIImageView.class]) icon.contentMode = UIViewContentModeScaleAspectFit;
    [box addSubview:icon];
    box.isAccessibilityElement = NO;
    box.accessibilityElementsHidden = YES;
    return box;
}

static UIView *withChevron(UIView *view) {
    UIImageView *chevron = SGSymbolView(@"chevron.right", 13, UIImageSymbolWeightSemibold, 16);
    CGFloat height = MAX(view.bounds.size.height, chevron.bounds.size.height);
    UIView *box = [[UIView alloc] initWithFrame:CGRectMake(0, 0, view.bounds.size.width + 8 + chevron.bounds.size.width, height)];
    view.center = CGPointMake(view.bounds.size.width / 2, height / 2);
    chevron.center = CGPointMake(box.bounds.size.width - chevron.bounds.size.width / 2, height / 2);
    [box addSubview:view];
    [box addSubview:chevron];
    return box;
}

#pragma mark - Choose a Link

@interface SGTabLinkPage : SGPage
- (instancetype)initWithDraft:(SGTabDraft *)draft presets:(NSArray<NSDictionary *> *)presets;
@end

@implementation SGTabLinkPage {
    SGTabDraft *_draft;
    NSArray<NSDictionary *> *_presets;
}

- (instancetype)initWithDraft:(SGTabDraft *)draft presets:(NSArray<NSDictionary *> *)presets {
    if (!(self = [super initWithStyle:UITableViewStyleInsetGrouped])) return nil;
    self.title = SGL(@"settings.addtab.choose_link.title", @"Choose a Link");
    _draft = draft;
    _presets = presets;
    return self;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)table {
    return 2;
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? (NSInteger)_presets.count : 1;
}

- (UIView *)tableView:(UITableView *)table viewForHeaderInSection:(NSInteger)section {
    return SGSectionHeader(table, section == 0 ? SGL(@"settings.addtab.spotify_pages.header", @"Spotify's pages") : SGL(@"settings.addtab.custom_link.header", @"Custom link"));
}

- (CGFloat)tableView:(UITableView *)table heightForHeaderInSection:(NSInteger)section {
    return SGSectionHeaderHeight();
}

- (UIView *)tableView:(UITableView *)table viewForFooterInSection:(NSInteger)section {
    return section == 1 ? SGSectionFooter(table, SGL(@"settings.addtab.custom_link.footer", @"Paste a share link or a spotify: URI.")) : nil;
}

- (CGFloat)tableView:(UITableView *)table heightForFooterInSection:(NSInteger)section {
    return section == 1 ? SGSectionFooterHeight(table, SGL(@"settings.addtab.custom_link.footer", @"Paste a share link or a spotify: URI.")) : CGFLOAT_MIN;
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = SGDequeueCell(table, @"link");
    if (path.section == 0) {
        NSDictionary *tab = _presets[(NSUInteger)path.row];
        BOOL current = [tab[SGTabURI] isEqualToString:_draft.uri];
        SGFillCell(cell, tab[SGTabTitle], tab[SGTabURI], nil, nil);
        cell.accessoryView = current ? SGSymbolView(@"checkmark", 15, UIImageSymbolWeightSemibold, 24) : previewOf(tab[SGTabIcon], NO, 24);
    } else {
        SGFillCell(cell, SGL(@"settings.addtab.enter_custom_link.title", @"Enter a custom link…"), nil, nil, @"link");
    }
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (path.section == 0) {
        NSDictionary *tab = _presets[(NSUInteger)path.row];
        _draft.uri = tab[SGTabURI];
        if (!_draft.title.length) _draft.title = tab[SGTabTitle];
        if (!_draft.iconChosen) {
            _draft.icon = tab[SGTabIcon];
            _draft.symbols = NO;
        }
        [self.navigationController popViewControllerAnimated:YES];
        return;
    }
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"settings.addtab.custom_link.alert.title", @"Custom Link") message:SGL(@"settings.addtab.custom_link.alert.message", @"A share link or a spotify: URI.") preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"spotify:playlist:…";
        field.text = self->_draft.uri;
        field.keyboardType = UIKeyboardTypeURL;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"common.cancel", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"settings.addtab.action.use_link", @"Use Link") style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self useLink:alert.textFields.firstObject.text];
    }]];
    SGPresentDark(alert);
    [self presentViewController:alert animated:YES completion:nil];
}

// Said here rather than by Spotify's "Couldn't open link" on the bar later, every time the tab is tapped.
- (void)useLink:(NSString *)text {
    NSURL *url = SGSpotifyURIFromText(text);
    BOOL spotify = [url.scheme.lowercaseString isEqualToString:@"spotify"];
    if (!spotify || routeOf(url, @"custom") == SGLinkRouteNone) {
        NSString *what = text.length ? text : @"nothing";
        SGPresentInformation(self, SGL(@"settings.addtab.invalid_link.alert.title", @"Can't Use That Link"),
                    spotify ? [NSString stringWithFormat:SGL(@"settings.addtab.invalid_link.no_handler.alert.message", @"Spotify has nowhere to open %@, so it would not work as a tab."), url.absoluteString]
                            : [NSString stringWithFormat:SGL(@"settings.addtab.invalid_link.not_uri.alert.message", @"%@ is not a share link or a spotify: URI."), what]);
        return;
    }
    _draft.uri = url.absoluteString;
    if (!_draft.title.length) _draft.title = _draft.uri;
    [self.navigationController popViewControllerAnimated:YES];
}

@end

#pragma mark - Choose an Icon

@interface SGTabIconPage : SGPage <UISearchResultsUpdating, UISearchControllerDelegate>
- (instancetype)initWithDraft:(SGTabDraft *)draft;
@end

@implementation SGTabIconPage {
    SGTabDraft *_draft;
    UISegmentedControl *_sets;
    UISearchController *_search;
    NSArray<NSString *> *_symbols;      // every SF Symbol, once SGLoadSymbolNames has them
    NSArray<NSArray<NSString *> *> *_sections;
    NSArray<NSString *> *_headers;
    NSString *_footer;
    NSUInteger _generation;   // a search that finishes after a newer one began is dropped
    BOOL _popAfterSearch;
}

- (instancetype)initWithDraft:(SGTabDraft *)draft {
    if (!(self = [super initWithStyle:UITableViewStyleInsetGrouped])) return nil;
    self.title = SGL(@"settings.addtab.choose_icon.title", @"Choose an Icon");
    _draft = draft;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _sets = [[UISegmentedControl alloc] initWithItems:@[@"Spotify Encore", @"SF Symbols"]];
    _sets.selectedSegmentIndex = _draft.symbols ? 1 : 0;
    [_sets addTarget:self action:@selector(filterNow) forControlEvents:UIControlEventValueChanged];
    self.navigationItem.titleView = _sets;

    _search = [[UISearchController alloc] initWithSearchResultsController:nil];
    _search.searchResultsUpdater = self;
    _search.delegate = self;
    _search.obscuresBackgroundDuringPresentation = NO;
    _search.searchBar.placeholder = SGL(@"settings.addtab.search_icons.placeholder", @"Search icons");
    _search.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    _search.searchBar.autocorrectionType = UITextAutocorrectionTypeNo;
    self.navigationItem.searchController = _search;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    // On 26 the field waits as a button in a toolbar at the bottom, where the thumb is.
    if (@available(iOS 26.0, *)) {
        self.navigationItem.preferredSearchBarPlacement = UINavigationItemSearchBarPlacementIntegratedButton;
        self.navigationItem.searchBarPlacementAllowsToolbarIntegration = YES;
        self.toolbarItems = @[[UIBarButtonItem flexibleSpaceItem], self.navigationItem.searchBarPlacementBarButtonItem];
    }
    self.definesPresentationContext = YES;

    __weak typeof(self) weakSelf = self;
    SGLoadSymbolNames(^(NSArray<NSString *> *names) {
        typeof(self) page = weakSelf;
        if (!page) return;
        page->_symbols = names;
        if (page->_sets.selectedSegmentIndex == 1 && page->_search.searchBar.text.length) [page filterNow];
    });
    [self filterNow];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (@available(iOS 26.0, *)) [self.navigationController setToolbarHidden:NO animated:animated];
    // Hundreds of rows want the whole height.
    UISheetPresentationController *sheet = self.navigationController.sheetPresentationController;
    [sheet animateChanges:^{
        sheet.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierLarge;
    }];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    _search.active = NO;
    [self.navigationController setToolbarHidden:YES animated:animated];
}

- (void)didDismissSearchController:(UISearchController *)search {
    if (!_popAfterSearch) return;
    _popAfterSearch = NO;
    [self.navigationController popViewControllerAnimated:YES];
}

- (void)updateSearchResultsForSearchController:(UISearchController *)search {
    NSUInteger generation = ++_generation;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        typeof(self) page = weakSelf;
        if (page && page->_generation == generation) [page filterNow];
    });
}

// Encore: the common glyphs, then the rest. SF Symbols: the common ones, or with a search, any symbol
// this iOS draws whose name holds the text.
- (void)filterNow {
    _generation++;
    NSString *text = [_search.searchBar.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    BOOL symbols = _sets.selectedSegmentIndex == 1;
    _footer = nil;
    if (text.length) {
        NSArray<NSString *> *pool = symbols ? (_symbols ?: SGCommonTabSymbols()) : SGEncoreGlyphNames();
        NSPredicate *match = [NSPredicate predicateWithFormat:@"SELF CONTAINS[c] %@", text];
        NSArray<NSString *> *found = [pool filteredArrayUsingPredicate:match];
        _sections = @[found];
        _headers = @[@""];
        if (!found.count) _footer = symbols && !_symbols ? SGL(@"settings.addtab.symbols_loading.footer", @"Still reading the list of SF Symbols…") : SGL(@"settings.addtab.no_icons_found.footer", @"No icon has that in its name.");
    } else if (symbols) {
        _sections = @[SGCommonTabSymbols()];
        _headers = @[SGL(@"settings.addtab.suggested_icons.header", @"Suggested")];
        _footer = SGL(@"settings.addtab.search_sf_symbols.footer", @"Search finds any SF Symbol.");
    } else {
        NSArray<NSString *> *common = SGCommonTabGlyphs();
        NSMutableArray<NSString *> *rest = [SGEncoreGlyphNames() mutableCopy];
        [rest removeObjectsInArray:common];
        _sections = @[common, rest];
        _headers = @[SGL(@"settings.addtab.suggested_icons.header", @"Suggested"), SGL(@"settings.addtab.all_glyphs.header", @"All glyphs")];
        if (!SGEncoreGlyphNames().count) _footer = SGL(@"settings.addtab.no_encore_glyphs.footer", @"This version of Spotify has no glyphs to offer. SF Symbols still work.");
    }
    [self.tableView reloadData];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)table {
    return (NSInteger)_sections.count;
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_sections[(NSUInteger)section].count;
}

- (UIView *)tableView:(UITableView *)table viewForHeaderInSection:(NSInteger)section {
    NSString *title = _headers[(NSUInteger)section];
    return title.length && _sections[(NSUInteger)section].count ? SGSectionHeader(table, title) : nil;
}

- (CGFloat)tableView:(UITableView *)table heightForHeaderInSection:(NSInteger)section {
    NSString *title = _headers[(NSUInteger)section];
    return title.length && _sections[(NSUInteger)section].count ? SGSectionHeaderHeight() : SGSectionGap;
}

- (BOOL)isLast:(NSInteger)section {
    return section == (NSInteger)_sections.count - 1;
}

- (UIView *)tableView:(UITableView *)table viewForFooterInSection:(NSInteger)section {
    return _footer && [self isLast:section] ? SGSectionFooter(table, _footer) : nil;
}

- (CGFloat)tableView:(UITableView *)table heightForFooterInSection:(NSInteger)section {
    return _footer && [self isLast:section] ? SGSectionFooterHeight(table, _footer) : CGFLOAT_MIN;
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = SGDequeueCell(table, @"icon");
    NSString *name = _sections[(NSUInteger)path.section][(NSUInteger)path.row];
    BOOL symbols = _sets.selectedSegmentIndex == 1;
    BOOL current = symbols == _draft.symbols && [name isEqualToString:_draft.icon];
    SGFillCell(cell, name, current ? SGL(@"settings.addtab.current_icon.subtitle", @"Current icon") : nil, nil, nil);
    // A preview is one of Spotify's views; setting a new accessory takes the old one off the reused cell.
    cell.accessoryView = previewOf(name, symbols, 28);
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    _draft.icon = _sections[(NSUInteger)path.section][(NSUInteger)path.row];
    _draft.symbols = _sets.selectedSegmentIndex == 1;
    _draft.iconChosen = YES;
    // A search still up is presented over the page and holds it there, so the pop waits for the search
    // to have gone (harness/addtab, `pick`).
    if (!_search.active) {
        [self.navigationController popViewControllerAnimated:YES];
        return;
    }
    _popAfterSearch = YES;
    _search.active = NO;
}

@end

#pragma mark - Add a Tab

typedef NS_ENUM(NSInteger, SGAddTabSection) {
    SGAddTabSectionName,
    SGAddTabSectionCustomize,
    SGAddTabSectionVisibility,
    SGAddTabSectionPlacement,
    SGAddTabSectionOrganizedRemove,
};

@interface SGAddTabPage : SGPage <UITextFieldDelegate>
@property (nonatomic, readonly) BOOL organized;
- (instancetype)initWithPresets:(NSArray<NSDictionary *> *)presets add:(void (^)(NSDictionary *tab))add;
@end

@implementation SGAddTabPage {
    SGTabDraft *_draft;
    NSArray<NSDictionary *> *_presets;
    void (^_add)(NSDictionary *tab);
    void (^_remove)(void);   // set while editing a tab, which the sheet then offers to remove
    UITextField *_name;
    BOOL _stock, _visible, _apart;
    NSString *_automaticName;
    void (^_commit)(NSDictionary *, BOOL, BOOL);
}

- (instancetype)initWithKind:(SGTabEditorKind)kind presets:(NSArray *)presets tab:(NSDictionary *)tab automaticName:(NSString *)name
                     visible:(BOOL)visible apart:(BOOL)apart save:(void (^)(NSDictionary *, BOOL, BOOL))save remove:(void (^)(void))remove {
    if (!(self = [self initWithPresets:presets add:nil])) return nil;
    _organized = YES;
    _stock = kind == SGTabEditorStock;
    _automaticName = [name copy];
    _visible = visible;
    _apart = apart;
    _commit = [save copy];
    _remove = [remove copy];
    [self loadTab:tab];
    return self;
}

// The same sheet over a tab already on the bar: its name, link and icon filled in, Save in place of Add.
- (instancetype)initWithTab:(NSDictionary *)tab presets:(NSArray<NSDictionary *> *)presets save:(void (^)(NSDictionary *tab))save remove:(void (^)(void))remove {
    if (!(self = [self initWithPresets:presets add:save])) return nil;
    _remove = [remove copy];
    [self loadTab:tab];
    return self;
}

- (void)loadTab:(NSDictionary *)tab {
    self.title = SGL(@"settings.addtab.edit_tab.title", @"Edit Tab");
    _draft.title = tab[SGTabTitle];
    _draft.uri = tab[SGTabURI];
    _draft.icon = tab[SGTabIcon] ?: (_stock ? nil : @"star");
    _draft.symbols = [tab[SGTabIconSet] isEqual:SGTabIconSetSymbols];
    // A link picked from the presets now leaves the name and the icon the tab has.
    _draft.iconChosen = YES;
}

- (instancetype)initWithPresets:(NSArray<NSDictionary *> *)presets add:(void (^)(NSDictionary *tab))add {
    if (!(self = [super initWithStyle:UITableViewStyleInsetGrouped])) return nil;
    self.title = SGL(@"settings.addtab.add_tab.title", @"Add a Tab");
    _draft = [SGTabDraft new];
    _draft.icon = @"star";
    _add = [add copy];
    NSMutableArray<NSDictionary *> *kept = [NSMutableArray array];
    for (NSDictionary *tab in presets) {
        if (routeOf([NSURL URLWithString:tab[SGTabURI]], @"preset") != SGLinkRouteNone) [kept addObject:tab];
    }
    _presets = kept;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:(_organized || _remove) ? SGL(@"common.save", @"Save") : SGL(@"common.add", @"Add") style:UIBarButtonItemStyleDone target:self action:@selector(addTab)];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;

    _name = [UITextField new];
    _name.placeholder = _automaticName ?: SGL(@"settings.addtab.name.placeholder", @"Name");
    _name.accessibilityLabel = SGL(@"settings.addtab.name.a11y", @"Name");
    _name.font = SGTitleFont();
    _name.textColor = UIColor.whiteColor;
    _name.clearButtonMode = UITextFieldViewModeWhileEditing;
    _name.autocorrectionType = UITextAutocorrectionTypeNo;
    _name.returnKeyType = UIReturnKeyDone;
    _name.delegate = self;
    [_name addTarget:self action:@selector(nameChanged) forControlEvents:UIControlEventEditingChanged];
}

// The pages pushed from here change the draft.
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (![_name.text isEqualToString:_draft.title ?: @""]) _name.text = _draft.title;
    self.navigationItem.rightBarButtonItem.enabled = _stock || _draft.uri.length > 0;
    [self.tableView reloadData];
}

- (void)nameChanged {
    _draft.title = _name.text;
}

- (BOOL)textFieldShouldReturn:(UITextField *)field {
    [field resignFirstResponder];
    return NO;
}

- (void)cancel {
    [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
}

- (void)addTab {
    if (!_stock && !_draft.uri.length) return;
    NSMutableDictionary *tab = [NSMutableDictionary dictionary];
    NSString *title = [_name.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    tab[SGTabTitle] = title.length ? title : _draft.uri;
    tab[SGTabURI] = _draft.uri;
    tab[SGTabIcon] = _draft.icon;
    if (_draft.symbols && _draft.icon) tab[SGTabIconSet] = SGTabIconSetSymbols;
    SGLog(@"add tab: %@", tab);
    void (^add)(NSDictionary *) = _add;
    [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
    if (_organized) _commit(tab, _visible, _apart);
    if (add) add(tab);
}

- (NSInteger)removeSection {
    return _organized ? SGAddTabSectionOrganizedRemove : SGAddTabSectionCustomize + 1;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)table {
    return self.removeSection + (_remove != nil);
}

- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    if (_organized && section == SGAddTabSectionPlacement) return 2;
    return section == SGAddTabSectionCustomize ? 2 : 1;
}

- (UIView *)tableView:(UITableView *)table viewForHeaderInSection:(NSInteger)section {
    if (section == self.removeSection || section == SGAddTabSectionVisibility) return nil;
    if (section == SGAddTabSectionPlacement) return SGSectionHeader(table, SGL(@"settings.addtab.placement", @"Placement"));
    return SGSectionHeader(table, section == SGAddTabSectionName ? SGL(@"settings.addtab.name.header", @"Name") : SGL(@"settings.addtab.customize.header", @"Customize"));
}

- (CGFloat)tableView:(UITableView *)table heightForHeaderInSection:(NSInteger)section {
    return section == self.removeSection || section == SGAddTabSectionVisibility ? SGSectionGap : SGSectionHeaderHeight();
}

- (CGFloat)tableView:(UITableView *)table heightForFooterInSection:(NSInteger)section {
    return CGFLOAT_MIN;
}

- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    if (path.section == SGAddTabSectionName) {
        UITableViewCell *cell = SGDequeueCell(table, @"name");
        SGFillCell(cell, nil, nil, nil, nil);
        if (_name.superview != cell.contentView) {
            _name.translatesAutoresizingMaskIntoConstraints = NO;
            [cell.contentView addSubview:_name];
            [NSLayoutConstraint activateConstraints:@[
                [_name.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:16],
                [_name.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-16],
                [_name.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor],
                [_name.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor],
                [_name.heightAnchor constraintGreaterThanOrEqualToConstant:44],
            ]];
        }
        return cell;
    }
    if (_organized && path.section == SGAddTabSectionVisibility) {
        UITableViewCell *cell = SGDequeueCell(table, @"visible");
        SGFillCell(cell, SGL(@"settings.addtab.visible", @"Show on bar"), nil, nil, nil);
        UISwitch *toggle = [UISwitch new];
        toggle.on = _visible;
        [toggle addTarget:self action:@selector(visibilityChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        return cell;
    }
    if (_organized && path.section == SGAddTabSectionPlacement) {
        UITableViewCell *cell = SGDequeueCell(table, @"placement");
        SGFillCell(cell, path.row ? SGL(@"settings.tabbar.placement.apart", @"Apart, on the right") : SGL(@"settings.tabbar.placement.main", @"Main bar"), nil, nil, nil);
        cell.accessoryType = path.row == _apart ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }
    if (path.section == self.removeSection) {
        UITableViewCell *cell = SGDequeueCell(table, @"remove");
        SGFillCell(cell, SGL(@"settings.addtab.remove_tab.title", @"Remove Tab"), nil, SGRed(), nil);
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        cell.accessibilityTraits = UIAccessibilityTraitButton;
        return cell;
    }
    UITableViewCell *cell = SGDequeueCell(table, @"customize");
    if (_stock && path.row == 1) {
        SGFillCell(cell, SGL(@"settings.addtab.automatic_icon", @"Use automatic icon"), nil, nil, nil);
    } else if (!_stock && path.row == 0) {
        SGFillCell(cell, SGL(@"settings.addtab.link.title", @"Link"), _draft.uri ?: SGL(@"settings.addtab.link.placeholder", @"Choose a page or paste a link"), nil, @"link");
        cell.accessoryView = SGSymbolView(@"chevron.right", 13, UIImageSymbolWeightSemibold, 16);
    } else {
        SGFillCell(cell, SGL(@"settings.addtab.icon.title", @"Icon"), _draft.icon ? iconSummary(_draft) : SGL(@"settings.addtab.automatic", @"Automatic"), nil, @"square.grid.2x2");
        cell.accessoryView = _draft.icon ? withChevron(previewOf(_draft.icon, _draft.symbols, 24)) : SGSymbolView(@"chevron.right", 13, UIImageSymbolWeightSemibold, 16);
    }
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (void)visibilityChanged:(UISwitch *)toggle {
    _visible = toggle.on;
}

- (void)tableView:(UITableView *)table didSelectRowAtIndexPath:(NSIndexPath *)path {
    [table deselectRowAtIndexPath:path animated:YES];
    if (path.section == self.removeSection) {
        [self confirmRemove];
        return;
    }
    if (_organized && path.section == SGAddTabSectionVisibility) return;
    if (_organized && path.section == SGAddTabSectionPlacement) {
        _apart = path.row != 0;
        [table reloadSections:[NSIndexSet indexSetWithIndex:path.section] withRowAnimation:UITableViewRowAnimationNone];
        return;
    }
    if (path.section != SGAddTabSectionCustomize) {
        [_name becomeFirstResponder];
        return;
    }
    [_name resignFirstResponder];
    if (_stock && path.row == 1) {
        _draft.icon = nil;
        _draft.symbols = NO;
        [table reloadData];
        return;
    }
    UIViewController *page = !_stock && path.row == 0 ? [[SGTabLinkPage alloc] initWithDraft:_draft presets:_presets]
                                           : [[SGTabIconPage alloc] initWithDraft:_draft];
    [self.navigationController pushViewController:page animated:YES];
}

// The tab, its link and its icon go with it, so the sheet asks first.
- (void)confirmRemove {
    NSString *name = _draft.title.length ? _draft.title : SGL(@"settings.addtab.this_tab.default_name", @"this tab");
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:nil message:[NSString stringWithFormat:SGL(@"settings.addtab.remove.alert.message", @"Remove %@ from the tab bar?"), name]
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"settings.addtab.remove.alert.action", @"Remove Tab") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        void (^remove)(void) = self->_remove;
        [self.presentingViewController dismissViewControllerAnimated:YES completion:nil];
        if (remove) remove();
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"common.cancel", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    alert.popoverPresentationController.sourceView = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:self.removeSection]];
    SGPresentDark(alert);
    [self presentViewController:alert animated:YES completion:nil];
}

@end

static void presentSheet(UIViewController *owner, SGAddTabPage *page) {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    // Outside Spotify's own stacks the sheet would take the system's appearance, light in light mode.
    SGPresentDark(nav);
    UISheetPresentationController *sheet = nav.sheetPresentationController;
    // Tall enough for the name and the two rows under the navigation bar, and Remove Tab while editing; the
    // keyboard lifts it.
    CGFloat height = [page numberOfSectionsInTableView:page.tableView] > 2 ? 400 : 320;
    UISheetPresentationControllerDetent *compact = [UISheetPresentationControllerDetent customDetentWithIdentifier:kCompactDetent resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
        return MIN(height, context.maximumDetentValue);
    }];
    sheet.detents = @[compact, UISheetPresentationControllerDetent.largeDetent];
    sheet.selectedDetentIdentifier = page.organized ? UISheetPresentationControllerDetentIdentifierLarge : kCompactDetent;
    sheet.prefersGrabberVisible = YES;
    sheet.prefersScrollingExpandsWhenScrolledToEdge = YES;
    [owner presentViewController:nav animated:YES completion:nil];
}

void SGPresentAddTabSheet(UIViewController *owner, NSArray<NSDictionary *> *presets, void (^add)(NSDictionary *tab)) {
    presentSheet(owner, [[SGAddTabPage alloc] initWithPresets:presets add:add]);
}

void SGPresentEditTabSheet(UIViewController *owner, NSArray<NSDictionary *> *presets, NSDictionary *tab,
                           void (^save)(NSDictionary *tab), void (^remove)(void)) {
    presentSheet(owner, [[SGAddTabPage alloc] initWithTab:tab presets:presets save:save remove:remove]);
}

void SGPresentOrganizeTabSheet(UIViewController *owner, SGTabEditorKind kind, NSArray<NSDictionary *> *presets,
                               NSDictionary *tab, NSString *automaticName, BOOL visible, BOOL apart,
                               void (^save)(NSDictionary *, BOOL, BOOL), void (^remove)(void)) {
    presentSheet(owner, [[SGAddTabPage alloc] initWithKind:kind presets:presets tab:tab automaticName:automaticName
                                                  visible:visible apart:apart save:save remove:remove]);
}
