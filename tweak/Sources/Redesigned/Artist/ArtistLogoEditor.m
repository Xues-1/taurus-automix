#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "ArtistLogoBinding.h"
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Shared/AnimatedArtwork/SGArtistLogoMedia.h"

static NSString *chooseTitle(void) { return SGL(@"settings.artist.logo.choose", @"Choose Logo"); }
static NSString *automaticTitle(void) { return SGL(@"settings.artist.logo.automatic", @"Use Automatic"); }
static NSString *editTitle(void) { return SGL(@"settings.artist.logo.edit", @"Edit Logo"); }
static NSString *writeProblem(void) {
    return SGL(@"settings.artist.logo.write_error", @"Couldn’t update the saved logo choice. Check your storage and try again.");
}
static NSString *imageProblem(void) {
    return SGL(@"settings.artist.logo.image_error", @"Couldn’t open this image. Try again or choose another image.");
}
static NSString *staleProblem(void) {
    return SGL(@"settings.artist.logo.stale", @"The saved choice has changed. Close this sheet and choose again.");
}
static SGArtistLogoAdjustments defaultDraft(void) { return (SGArtistLogoAdjustments){NO, 1, 0, SGArtistLogoTintOriginal}; }

@interface SGRLogoStage : UIView
@property (nonatomic, weak) UIView *anchor;
@property (nonatomic, strong) SGRHeaderInfo *preview;
@property (nonatomic, strong) NSLayoutConstraint *stageHeight;
@end
@implementation SGRLogoStage
static const CGFloat minimumStageHeight = 104;
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _stageHeight = [self.heightAnchor constraintEqualToConstant:minimumStageHeight];
    _stageHeight.active = YES;
    return self;
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat width = self.anchor.bounds.size.width;
    if (width <= 0 || self.bounds.size.width <= 0) return;
    CGFloat factor = MIN(1, self.bounds.size.width / width);
    CGFloat wanted = MAX(minimumStageHeight, ceil((2*self.preview.pinnedTop + [self.preview titleHeightForWidth:width]) * factor));
    if (_stageHeight.constant != wanted) _stageHeight.constant = wanted;
    CGFloat height = self.preview.pinnedTop + [self.preview contentHeightForWidth:width];
    self.preview.bounds = CGRectMake(0, 0, width, height);
    self.preview.transform = CGAffineTransformMakeScale(factor, factor);
    self.preview.center = CGPointMake(CGRectGetMidX(self.bounds), height * factor / 2);
}
@end

@interface SGRArtistLogoSheet : UIViewController <PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate>
@property (nonatomic, strong) SGArtistLogoEdit *edit;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, strong) UIColor *field;
@property (nonatomic, weak) UIView *anchor;
@property (nonatomic, copy) BOOL (^current)(void);
@end

@implementation SGRArtistLogoSheet {
    UIStackView *_stack;
    NSProgress *_work, *_provider;
    NSURL *_file;
    UIImage *_image, *_foreground;
    CGRect _ink, _foregroundInk;
    NSProgress *_selection;
    SGArtistLogoAdjustments _draft;
    SGRHeaderInfo *_preview;
    UISlider *_scale, *_offset;
    UISwitch *_trim, *_removeBackground;
    UISegmentedControl *_tint;
    BOOL _submitting;
    id _observer;
}

- (void)discard {
    [_selection cancel];
    [_work cancel];
    [_provider cancel];
    if (_file) [NSFileManager.defaultManager removeItemAtURL:_file error:nil];
    _file = nil;
}
- (void)dealloc {
    if (_observer) [NSNotificationCenter.defaultCenter removeObserver:_observer];
    [self discard];
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentation { [self discard]; }
- (void)close { [self discard]; [self dismissViewControllerAnimated:YES completion:nil]; }

- (void)viewDidLoad {
    [super viewDidLoad];
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    if (@available(iOS 26, *)) self.view.backgroundColor = UIColor.clearColor;
    else self.view.backgroundColor = UIColor.systemBackgroundColor;
    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:scroll];
    _stack = [UIStackView new];
    _stack.axis = UILayoutConstraintAxisVertical;
    _stack.spacing = 12;
    _stack.translatesAutoresizingMaskIntoConstraints = NO;
    [scroll addSubview:_stack];
    UILayoutGuide *content = scroll.contentLayoutGuide, *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor], [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:safe.topAnchor], [scroll.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [_stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:16], [_stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16],
        [_stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:16], [_stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-16],
        [_stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32]
    ]];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:SGL(@"common.cancel", @"Cancel")
        style:UIBarButtonItemStylePlain target:self action:@selector(close)];
    [self menu];
    __weak typeof(self) weak = self;
    _observer = [NSNotificationCenter.defaultCenter addObserverForName:SGArtistLogosDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        dispatch_block_t update = ^{
            SGRArtistLogoSheet *sheet = weak;
            if (sheet && !sheet->_submitting && (!note.object || [note.object isEqual:sheet.edit.artistURI]) && sheet.edit.superseded) {
                sheet.navigationItem.prompt = staleProblem();
                if (sheet->_preview) sheet->_stack.userInteractionEnabled = NO;
            }
        };
        if (NSThread.isMainThread) update(); else dispatch_async(dispatch_get_main_queue(), update);
    }];
}

- (UILabel *)label:(NSString *)text {
    UILabel *view = [UILabel new];
    view.text = text;
    view.numberOfLines = 0;
    view.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    view.adjustsFontForContentSizeCategory = YES;
    [_stack addArrangedSubview:view];
    return view;
}
- (UIButton *)button:(NSString *)title symbol:(NSString *)symbol action:(SEL)action {
    UIButtonConfiguration *config = UIButtonConfiguration.tintedButtonConfiguration;
    config.title = title;
    config.image = [UIImage systemImageNamed:symbol];
    config.imagePadding = 8;
    UIButton *button = [UIButton buttonWithConfiguration:config primaryAction:nil];
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    [button.heightAnchor constraintGreaterThanOrEqualToConstant:44].active = YES;
    [_stack addArrangedSubview:button];
    return button;
}
- (void)page:(NSString *)title {
    self.title = title;
    self.navigationItem.rightBarButtonItem = nil;
    for (UIView *v in _stack.arrangedSubviews) [v removeFromSuperview];
    _preview = nil;
    [self label:self.artist].accessibilityTraits |= UIAccessibilityTraitHeader;
}
- (void)menu {
    [self page:chooseTitle()];
    if (_edit.revisionID) [self button:editTitle() symbol:@"slider.horizontal.3" action:@selector(editSaved)];
    [self button:SGL(@"settings.artist.logo.photos", @"Choose from Photos") symbol:@"photo" action:@selector(photos)];
    [self button:SGL(@"settings.artist.logo.files", @"Choose from Files") symbol:@"folder" action:@selector(files)];
    BOOL automatic = _edit && !_edit.revisionID;
    UIButton *button = [self button:automaticTitle() symbol:automatic ? @"checkmark" : @"arrow.uturn.backward" action:@selector(automatic)];
    if (automatic) button.accessibilityTraits |= UIAccessibilityTraitSelected;
}
- (void)failure:(NSError *)error reason:(NSString *)reason {
    if ([error.domain isEqual:NSCocoaErrorDomain] && error.code == NSUserCancelledError)
        reason = staleProblem();
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"settings.artist.logo.failed", @"Logo not changed")
        message:reason preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"common.ok", @"OK") style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);
    [self presentViewController:alert animated:YES completion:nil];
}
- (BOOL)canEdit {
    if (_submitting) return NO;
    if (!self.current()) { [self close]; return NO; }
    if (_edit.superseded) { [self failure:nil reason:staleProblem()]; return NO; }
    if (_edit) return YES;
    [self failure:nil reason:SGL(@"settings.artist.logo.unavailable", @"Custom logo storage is unavailable.")]; return NO;
}
- (void)automatic {
    if (![self canEdit]) return;
    if (!_edit.revisionID) { [self close]; return; }
    [self write:^BOOL(NSError **error) { return [self.edit remove:error]; }];
}
- (void)loading {
    [self discard];
    _foreground = nil;
    [self page:editTitle()];
    [self label:SGL(@"settings.artist.logo.loading", @"Loading image…")];
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [_stack addArrangedSubview:spinner];
    [spinner startAnimating];
    _work = [NSProgress progressWithTotalUnitCount:-1];
}
- (BOOL)active {
    return !_work.cancelled && self.anchor.window && self.current() && self.navigationController.presentingViewController &&
        !self.navigationController.isBeingDismissed;
}
- (void)editSaved {
    if (![self canEdit]) return;
    [self loading];
    NSProgress *selection = _work;
    SGArtistLogoReadOriginal(self.edit, ^(UIImage *image, CGRect ink, NSError *error) {
        if (selection.cancelled) return;
        if (![self active]) { [self close]; return; }
        if (self.edit.superseded) { [self menu]; [self failure:nil reason:staleProblem()]; return; }
        if (!image) { [self menu]; [self failure:error reason:imageProblem()]; return; }
        self->_image = image; self->_ink = ink; self->_draft = self.edit.adjustments;
        [self editor];
    });
}
- (void)photos {
    if (![self canEdit]) return;
    PHPickerConfiguration *config = [PHPickerConfiguration new];
    config.filter = PHPickerFilter.imagesFilter; config.selectionLimit = 1;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
    picker.delegate = self;
    SGPresentDark(picker);
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)files {
    if (![self canEdit]) return;
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeImage] asCopy:NO];
    picker.delegate = self;
    SGPresentDark(picker);
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)copied:(NSURL *)file error:(NSError *)reason progress:(NSProgress *)progress {
    void (^finish)(NSData *, CGRect, NSError *) = ^(NSData *png, CGRect rect, NSError *error) {
        UIImage *image = png ? [UIImage imageWithData:png] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (progress.cancelled) {
                if (file) [NSFileManager.defaultManager removeItemAtURL:file error:nil];
                return;
            }
            if (!image || ![self active] || self.edit.superseded) {
                if (file) [NSFileManager.defaultManager removeItemAtURL:file error:nil];
                if ([self active]) {
                    [self menu];
                    if (self.edit.superseded) [self failure:nil reason:staleProblem()];
                    else if (!([error.domain isEqual:NSCocoaErrorDomain] && error.code == NSUserCancelledError)) [self failure:error reason:imageProblem()];
                }
                else if (!progress.cancelled) [self close];
                return;
            }
            self->_file = file; self->_ink = rect; self->_image = image; self->_draft = defaultDraft();
            [self editor];
        });
    };
    if (!file) finish(nil, CGRectZero, reason);
    else SGArtistLogoNormalize(file, progress, finish);
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    NSItemProvider *item = results.firstObject.itemProvider;
    [picker dismissViewControllerAnimated:YES completion:^{
        if (!item) return;
        [self loading];
        NSProgress *progress = self->_work;
        self->_provider = [item loadFileRepresentationForTypeIdentifier:UTTypeImage.identifier completionHandler:^(NSURL *url, NSError *error) {
            NSError *reason = error;
            NSURL *file = url ? SGArtistLogoCopyProviderFile(url, progress, &reason) : nil;
            [self copied:file error:reason progress:progress];
        }];
    }];
}
- (void)documentPicker:(UIDocumentPickerViewController *)picker didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;
    [self loading];
    NSProgress *progress = _work;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        NSURL *file = SGArtistLogoCopyScopedFile(url, progress, &error);
        [self copied:file error:error progress:progress];
    });
}

- (UISlider *)slider:(NSString *)title minimum:(CGFloat)minimum maximum:(CGFloat)maximum {
    [self label:title];
    UISlider *slider = [UISlider new];
    slider.accessibilityLabel = title;
    slider.minimumValue = minimum;
    slider.maximumValue = maximum;
    [slider addTarget:self action:@selector(adjust) forControlEvents:UIControlEventValueChanged];
    [_stack addArrangedSubview:slider];
    return slider;
}
- (void)editor {
    [self page:editTitle()];
    SGRLogoStage *stage = [SGRLogoStage new];
    stage.accessibilityElementsHidden = YES;
    stage.anchor = self.anchor;
    stage.backgroundColor = self.field;
    stage.clipsToBounds = YES;
    [_stack addArrangedSubview:stage];
    _preview = [SGRHeaderInfo new];
    _preview.largeTitle = YES;
    _preview.pinnedTop = 16;
    [_preview showTitle:self.artist creator:nil length:nil about:nil];
    stage.preview = _preview;
    __weak SGRLogoStage *weakStage = stage;
    _preview.titleGeometryChanged = ^{ [weakStage setNeedsLayout]; };
    [stage addSubview:_preview];
    if (@available(iOS 17.0, *)) {
        NSString *title = SGL(@"settings.artist.logo.remove_background", @"Remove background");
        [self label:title];
        _removeBackground = [UISwitch new];
        _removeBackground.accessibilityLabel = title;
        [_removeBackground addTarget:self action:@selector(selectBackground) forControlEvents:UIControlEventValueChanged];
        [_stack addArrangedSubview:_removeBackground];
    }
    NSString *trim = SGL(@"settings.artist.logo.trim", @"Trim transparent edges");
    [self label:trim];
    _trim = [UISwitch new];
    _trim.accessibilityLabel = trim;
    [_trim addTarget:self action:@selector(adjust) forControlEvents:UIControlEventValueChanged];
    [_stack addArrangedSubview:_trim];
    _scale = [self slider:SGL(@"settings.artist.logo.scale", @"Scale") minimum:0.5 maximum:2];
    _offset = [self slider:SGL(@"settings.artist.logo.offset", @"Vertical offset") minimum:-32 maximum:32];
    NSString *tint = SGL(@"settings.artist.logo.tint", @"Tint");
    [self label:tint];
    _tint = [[UISegmentedControl alloc] initWithItems:@[SGL(@"settings.artist.logo.original", @"Original"),
        SGL(@"settings.artist.logo.white", @"White"), SGL(@"settings.artist.logo.accent", @"Accent")]];
    _tint.accessibilityLabel = tint;
    [_tint addTarget:self action:@selector(adjust) forControlEvents:UIControlEventValueChanged];
    [_stack addArrangedSubview:_tint];
    [self button:SGL(@"common.reset", @"Reset") symbol:@"arrow.counterclockwise" action:@selector(reset)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:SGL(@"common.save", @"Save")
        style:UIBarButtonItemStyleDone target:self action:@selector(save)];
    [self updateControls];
}
- (void)updateControls {
    _trim.on = _draft.trim; _scale.value = _draft.scale; _offset.value = _draft.offsetY;
    _tint.selectedSegmentIndex = _draft.tint;
    _removeBackground.on = _draft.removeBackground;
    [self selectBackground];
}
- (void)selectBackground {
    [_selection cancel];
    self.navigationItem.prompt = nil;
    _draft.removeBackground = _removeBackground.on;
    [self adjust];
    BOOL pending = _draft.removeBackground && !_foreground;
    self.navigationItem.rightBarButtonItem.enabled = !pending;
    if (!pending) return;
    __weak typeof(self) weak = self;
    _selection = SGArtistLogoPreviewForeground(_image, _ink, ^(UIImage *image, CGRect ink) {
        SGRArtistLogoSheet *sheet = weak;
        if (!sheet || ![sheet active] || sheet.edit.superseded) return;
        if (image == sheet->_image) {
            [sheet->_removeBackground setOn:NO animated:YES];
            sheet->_draft.removeBackground = NO;
            sheet.navigationItem.prompt = SGL(@"settings.artist.logo.no_subject", @"Couldn’t isolate a subject. Keeping the original logo.");
        } else {
            sheet->_foreground = image;
            sheet->_foregroundInk = ink;
        }
        [sheet adjust];
        sheet.navigationItem.rightBarButtonItem.enabled = YES;
    });
}
- (void)reset { _draft = defaultDraft(); [self updateControls]; }
- (void)adjust {
    _draft.trim = _trim.on; _draft.scale = _scale.value; _draft.offsetY = _offset.value; _draft.tint = _tint.selectedSegmentIndex;
    _scale.accessibilityValue = [NSString stringWithFormat:SGL(@"settings.artist.logo.percent", @"%.0f percent"), 100 * _draft.scale];
    _offset.accessibilityValue = [NSString stringWithFormat:SGL(@"settings.artist.logo.points", @"%.1f points"), _draft.offsetY];
    BOOL cut = _draft.removeBackground && _foreground;
    [_preview showTitleImage:cut ? _foreground : _image trimRect:cut ? _foregroundInk : _ink adjustments:_draft];
}
- (void)setSubmitting:(BOOL)submitting {
    _submitting = submitting;
    self.navigationController.modalInPresentation = submitting;
    self.navigationItem.rightBarButtonItem.enabled = !submitting;
    self.navigationItem.leftBarButtonItem.enabled = !submitting;
    _stack.userInteractionEnabled = !submitting;
}
- (void)finished:(NSError *)error {
    if (!error || !self.current()) { [self close]; return; }
    [self setSubmitting:NO];
    [self failure:error reason:writeProblem()];
}
- (void)write:(BOOL (^)(NSError **))operation {
    [self setSubmitting:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        operation(&error);
        dispatch_async(dispatch_get_main_queue(), ^{ [self finished:error]; });
    });
}
- (void)save {
    if (![self canEdit]) return;
    SGArtistLogoAdjustments draft = _draft;
    if (!_file) { [self write:^BOOL(NSError **error) { return [self.edit saveAdjustments:draft error:error]; }]; return; }
    [self setSubmitting:YES];
    [_edit importFile:_file adjustments:draft progress:_work done:^(NSError *error) {
        [self finished:error];
    }];
}
@end

void SGRChooseArtistLogo(UIView *anchor, SGArtistLogoEdit *edit, NSString *name, UIColor *field, BOOL (^current)(void)) {
    UIResponder *owner = anchor;
    while (owner && ![owner isKindOfClass:UIViewController.class]) owner = owner.nextResponder;
    UIViewController *presenter = (UIViewController *)owner;
    if (!anchor.window || !current() || ![anchor isDescendantOfView:presenter.viewIfLoaded] || presenter.presentedViewController) return;
    [[UIImpactFeedbackGenerator new] impactOccurred];
    SGRArtistLogoSheet *sheet = [SGRArtistLogoSheet new];
    sheet.anchor = anchor; sheet.current = current; sheet.artist = name; sheet.field = field;
    sheet.edit = edit;
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:sheet];
    nav.modalPresentationStyle = UIModalPresentationPageSheet;
    SGPresentDark(nav);
    nav.presentationController.delegate = sheet;
    if (!current() || edit.superseded) return;
    [presenter presentViewController:nav animated:YES completion:nil];
}
