#import "Core/SGCore.h"
#import "Core/SGTopController.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/Navigation/Links.h"
#import "Shared/LibrarySearch/SGRLibrarySongIndex.h"
#import "LibrarySongSearchView.h"

static const CGFloat kHeaderHeight = 32.0;
static const CGFloat kRowHeight = 56.0;
static const CGFloat kArtSize = 48.0;
static const CGFloat kTextGap = 12.0;
static const NSUInteger kInlineLimit = 5;

static NSCache<NSString *, UIImage *> *artworkCache(void) {
    static NSCache<NSString *, UIImage *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 250;
    });
    return cache;
}

static void loadArtwork(NSString *urlStr, UIImageView *imageView, NSString *expectedURI) {
    imageView.image = [UIImage systemImageNamed:@"music.note"];
    imageView.tintColor = UIColor.tertiaryLabelColor;
    imageView.contentMode = UIViewContentModeCenter;
    if (!urlStr.length) return;
    UIImage *cached = [artworkCache() objectForKey:urlStr];
    if (cached) {
        imageView.image = cached;
        imageView.contentMode = UIViewContentModeScaleAspectFill;
        return;
    }
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) return;
    __weak UIImageView *weakView = imageView;
    [[NSURLSession.sharedSession dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        if (err || !data.length) return;
        UIImage *img = [UIImage imageWithData:data];
        if (!img) return;
        [artworkCache() setObject:img forKey:urlStr];
        dispatch_async(dispatch_get_main_queue(), ^{
            UIImageView *iv = weakView;
            if (!iv || ![iv.accessibilityHint isEqualToString:expectedURI]) return;
            iv.image = img;
            iv.contentMode = UIViewContentModeScaleAspectFill;
        });
    }] resume];
}

static UIMenu *trackContextMenu(SGRLibraryTrack *track) {
    NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
    [actions addObject:[UIAction actionWithTitle:@"Play" image:[UIImage systemImageNamed:@"play.fill"] identifier:nil handler:^(UIAction *a) {
        if (track.uri.length) SGOpenSpotifyURI([NSURL URLWithString:track.uri]);
    }]];
    if (track.albumURI.length) {
        [actions addObject:[UIAction actionWithTitle:@"Go to Album" image:[UIImage systemImageNamed:@"opticaldisc"] identifier:nil handler:^(UIAction *a) {
            SGOpenSpotifyURI([NSURL URLWithString:track.albumURI]);
        }]];
    }
    if (track.artistURI.length) {
        [actions addObject:[UIAction actionWithTitle:@"Go to Artist" image:[UIImage systemImageNamed:@"music.mic"] identifier:nil handler:^(UIAction *a) {
            SGOpenSpotifyURI([NSURL URLWithString:track.artistURI]);
        }]];
    }
    if (track.trackID.length) {
        [actions addObject:[UIAction actionWithTitle:@"Copy Link" image:[UIImage systemImageNamed:@"doc.on.doc"] identifier:nil handler:^(UIAction *a) {
            UIPasteboard.generalPasteboard.string = [NSString stringWithFormat:@"https://open.spotify.com/track/%@", track.trackID];
        }]];
        [actions addObject:[UIAction actionWithTitle:@"Share" image:[UIImage systemImageNamed:@"square.and.arrow.up"] identifier:nil handler:^(UIAction *a) {
            NSURL *shareURL = [NSURL URLWithString:[NSString stringWithFormat:@"https://open.spotify.com/track/%@", track.trackID]];
            UIViewController *top = SGTopControllerInWindow(SGAppWindow(), nil, nil);
            if (!top || !shareURL) return;
            UIActivityViewController *vc = [[UIActivityViewController alloc] initWithActivityItems:@[shareURL] applicationActivities:nil];
            [top presentViewController:vc animated:YES completion:nil];
        }]];
    }
    return [UIMenu menuWithTitle:track.title ?: @"" children:actions];
}

#pragma mark - SGRLibrarySongRowView

@interface SGRLibrarySongRowView : UIControl
@property (nonatomic, strong) SGRLibraryTrack *track;
- (void)configureWithTrack:(SGRLibraryTrack *)track showSeparator:(BOOL)showSep;
@end

@implementation SGRLibrarySongRowView {
    UIImageView *_artView;
    UILabel *_titleLabel;
    UIImageView *_explicitView;
    UILabel *_subtitleLabel;
    UIButton *_moreButton;
    UIView *_separator;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _artView = [UIImageView new];
    _artView.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    _artView.layer.cornerRadius = SGRRadiusThumb;
    _artView.layer.cornerCurve = kCACornerCurveContinuous;
    _artView.clipsToBounds = YES;
    [self addSubview:_artView];

    _titleLabel = [UILabel new];
    _titleLabel.font = [UIFont systemFontOfSize:15.5 weight:UIFontWeightMedium];
    _titleLabel.textColor = SGRPrimary();
    [self addSubview:_titleLabel];

    _explicitView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"e.square.fill"]];
    _explicitView.tintColor = SGRSecondary();
    _explicitView.contentMode = UIViewContentModeScaleAspectFit;
    [self addSubview:_explicitView];

    _subtitleLabel = [UILabel new];
    _subtitleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightRegular];
    _subtitleLabel.textColor = SGRSecondary();
    [self addSubview:_subtitleLabel];

    _moreButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *moreCfg = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightMedium];
    [_moreButton setImage:[UIImage systemImageNamed:@"ellipsis" withConfiguration:moreCfg] forState:UIControlStateNormal];
    _moreButton.tintColor = SGRSecondary();
    _moreButton.showsMenuAsPrimaryAction = YES;
    [self addSubview:_moreButton];

    _separator = [UIView new];
    _separator.backgroundColor = SGRHairline();
    [self addSubview:_separator];

    [self addTarget:self action:@selector(touchDown) forControlEvents:UIControlEventTouchDown];
    [self addTarget:self action:@selector(touchUp) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel];
    return self;
}

- (void)touchDown { self.backgroundColor = [UIColor colorWithWhite:1 alpha:0.06]; }
- (void)touchUp { self.backgroundColor = UIColor.clearColor; }

- (void)configureWithTrack:(SGRLibraryTrack *)track showSeparator:(BOOL)showSep {
    _track = track;
    _artView.accessibilityHint = track.uri;
    loadArtwork(track.artworkURL, _artView, track.uri);
    _titleLabel.text = track.title ?: @"";
    _explicitView.hidden = !track.explicitTrack;

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (track.artist.length) [parts addObject:track.artist];
    if (track.album.length) [parts addObject:track.album];
    if (track.year.length) [parts addObject:track.year];
    _subtitleLabel.text = [parts componentsJoinedByString:@" · "];
    _moreButton.menu = trackContextMenu(track);
    _separator.hidden = !showSep;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGFloat h = self.bounds.size.height;
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat margin = SGRSideMargin;
    CGFloat moreSize = 32;

    if (rtl) {
        _artView.frame = CGRectMake(w - margin - kArtSize, round((h - kArtSize) / 2), kArtSize, kArtSize);
        _moreButton.frame = CGRectMake(margin, round((h - moreSize) / 2), moreSize, moreSize);
    } else {
        _artView.frame = CGRectMake(margin, round((h - kArtSize) / 2), kArtSize, kArtSize);
        _moreButton.frame = CGRectMake(w - margin - moreSize, round((h - moreSize) / 2), moreSize, moreSize);
    }

    CGFloat textX = rtl ? (CGRectGetMaxX(_moreButton.frame) + 8) : (CGRectGetMaxX(_artView.frame) + kTextGap);
    CGFloat textMaxX = rtl ? (CGRectGetMinX(_artView.frame) - kTextGap) : (CGRectGetMinX(_moreButton.frame) - 8);
    CGFloat textW = MAX(0, textMaxX - textX);

    CGFloat titleH = ceil(_titleLabel.font.lineHeight);
    CGFloat subH = ceil(_subtitleLabel.font.lineHeight);
    CGFloat topY = round((h - (titleH + 2 + subH)) / 2);

    if (!_explicitView.hidden) {
        CGFloat exSize = 13;
        CGSize needed = [_titleLabel sizeThatFits:CGSizeMake(MAX(0, textW - exSize - 5), titleH)];
        CGFloat usedTitleW = MIN(needed.width, MAX(0, textW - exSize - 5));
        if (rtl) {
            _titleLabel.frame = CGRectMake(textMaxX - usedTitleW, topY, usedTitleW, titleH);
            _explicitView.frame = CGRectMake(CGRectGetMinX(_titleLabel.frame) - 5 - exSize, topY + round((titleH - exSize) / 2), exSize, exSize);
        } else {
            _titleLabel.frame = CGRectMake(textX, topY, usedTitleW, titleH);
            _explicitView.frame = CGRectMake(CGRectGetMaxX(_titleLabel.frame) + 5, topY + round((titleH - exSize) / 2), exSize, exSize);
        }
    } else {
        _titleLabel.frame = CGRectMake(textX, topY, textW, titleH);
    }
    _subtitleLabel.frame = CGRectMake(textX, topY + titleH + 2, textW, subH);

    CGFloat px = 1.0 / MAX(1.0, self.window.screen.scale ?: UIScreen.mainScreen.scale);
    CGFloat sepLeft = rtl ? 0 : CGRectGetMaxX(_artView.frame) + kTextGap;
    CGFloat sepRight = rtl ? CGRectGetMinX(_artView.frame) - kTextGap : w;
    _separator.frame = CGRectMake(sepLeft, h - px, MAX(0, sepRight - sepLeft), px);
}
@end

#pragma mark - SGRLibrarySongResultsView

@implementation SGRLibrarySongResultsView {
    UILabel *_headerLabel;
    UIButton *_seeAllButton;
    NSMutableArray<SGRLibrarySongRowView *> *_rowViews;
    NSArray<SGRLibraryTrack *> *_allMatches;
    NSString *_query;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.backgroundColor = UIColor.clearColor;
    _headerLabel = [UILabel new];
    _headerLabel.text = @"Songs";
    _headerLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    _headerLabel.textColor = SGRPrimary();
    [self addSubview:_headerLabel];

    _seeAllButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _seeAllButton.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    [_seeAllButton setTitleColor:SGRSecondary() forState:UIControlStateNormal];
    [_seeAllButton addTarget:self action:@selector(seeAllTapped) forControlEvents:UIControlEventTouchUpInside];
    [self addSubview:_seeAllButton];

    _rowViews = [NSMutableArray array];
    for (NSUInteger i = 0; i < kInlineLimit; i++) {
        SGRLibrarySongRowView *row = [SGRLibrarySongRowView new];
        [row addTarget:self action:@selector(rowTapped:) forControlEvents:UIControlEventTouchUpInside];
        [self addSubview:row];
        [_rowViews addObject:row];
    }
    return self;
}

- (void)rowTapped:(SGRLibrarySongRowView *)sender {
    if (self.onSelectTrack && sender.track) self.onSelectTrack(sender.track);
}

- (void)seeAllTapped {
    if (self.onSeeAll && _allMatches.count) self.onSeeAll(_allMatches, _query);
}

- (void)updateWithMatches:(NSArray<SGRLibraryTrack *> *)matches query:(NSString *)query {
    _allMatches = matches ?: @[];
    _query = [query copy];
    NSUInteger shown = MIN(_allMatches.count, kInlineLimit);
    _headerLabel.hidden = (shown == 0);
    _seeAllButton.hidden = (_allMatches.count <= kInlineLimit);
    if (_allMatches.count > kInlineLimit) {
        [_seeAllButton setTitle:[NSString stringWithFormat:@"See All (%lu) ›", (unsigned long)_allMatches.count] forState:UIControlStateNormal];
    }
    for (NSUInteger i = 0; i < kInlineLimit; i++) {
        SGRLibrarySongRowView *row = _rowViews[i];
        if (i < shown) {
            row.hidden = NO;
            [row configureWithTrack:_allMatches[i] showSeparator:(i + 1 < shown)];
        } else {
            row.hidden = YES;
        }
    }
    [self setNeedsLayout];
}

- (CGFloat)preferredHeightForWidth:(CGFloat)width {
    (void)width;
    NSUInteger shown = MIN(_allMatches.count, kInlineLimit);
    if (shown == 0) return 0;
    return kHeaderHeight + (CGFloat)shown * kRowHeight + 8.0;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat margin = SGRSideMargin;
    [_seeAllButton sizeToFit];
    CGFloat btnW = _seeAllButton.bounds.size.width;
    if (rtl) {
        _seeAllButton.frame = CGRectMake(margin, 2, btnW, kHeaderHeight - 2);
        CGFloat hdrX = margin + (_seeAllButton.hidden ? 0 : btnW + 8);
        _headerLabel.frame = CGRectMake(hdrX, 2, MAX(0, w - margin - hdrX), kHeaderHeight - 2);
    } else {
        CGFloat hdrW = MAX(0, w - margin * 2 - (_seeAllButton.hidden ? 0 : btnW + 8));
        _headerLabel.frame = CGRectMake(margin, 2, hdrW, kHeaderHeight - 2);
        _seeAllButton.frame = CGRectMake(w - margin - btnW, 2, btnW, kHeaderHeight - 2);
    }

    NSUInteger shown = MIN(_allMatches.count, kInlineLimit);
    CGFloat y = kHeaderHeight;
    for (NSUInteger i = 0; i < shown; i++) {
        _rowViews[i].frame = CGRectMake(0, y, w, kRowHeight);
        y += kRowHeight;
    }
}
@end

#pragma mark - SGRLibrarySongSearchAllController

@implementation SGRLibrarySongSearchAllController {
    NSArray<SGRLibraryTrack *> *_matches;
}

- (instancetype)initWithMatches:(NSArray<SGRLibraryTrack *> *)matches query:(NSString *)query {
    if (!(self = [super initWithStyle:UITableViewStylePlain])) return nil;
    _matches = [matches copy] ?: @[];
    self.title = query.length ? [NSString stringWithFormat:@"Songs · \"%@\"", query] : @"Songs";
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.tableView.backgroundColor = SGRNeutralField();
    self.tableView.rowHeight = kRowHeight;
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
}

- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)_matches.count;
}

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"song"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"song"];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.backgroundColor = UIColor.clearColor;
    SGRLibrarySongRowView *row = [cell.contentView viewWithTag:9091];
    if (!row) {
        row = [[SGRLibrarySongRowView alloc] initWithFrame:cell.contentView.bounds];
        row.tag = 9091;
        row.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        row.userInteractionEnabled = NO;
        [cell.contentView addSubview:row];
    }
    [row configureWithTrack:_matches[(NSUInteger)indexPath.row] showSeparator:((NSUInteger)indexPath.row + 1 < _matches.count)];
    return cell;
}

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tv deselectRowAtIndexPath:indexPath animated:YES];
    SGRLibraryTrack *track = _matches[(NSUInteger)indexPath.row];
    if (track.uri.length) SGOpenSpotifyURI([NSURL URLWithString:track.uri]);
}
@end
