#import "AutoMixFallbackUI.h"
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"

@interface SGAutoMixFallbackSheetController : UIViewController
- (instancetype)initWithTitle:(NSString *)titleText message:(NSString *)messageText onSwitch:(void (^)(void))onSwitch;
@end

@implementation SGAutoMixFallbackSheetController {
    NSString *_titleText;
    NSString *_messageText;
    void (^_onSwitch)(void);
}

- (instancetype)initWithTitle:(NSString *)titleText message:(NSString *)messageText onSwitch:(void (^)(void))onSwitch {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _titleText = [titleText copy];
        _messageText = [messageText copy];
        _onSwitch = [onSwitch copy];
        self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.clearColor;

    UIView *card = [UIView new];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:card];

    static char kFallbackGlassKey;
    UIVisualEffectView *glass = SGGlassFor(card, &kFallbackGlassKey);
    glass.frame = card.bounds;
    glass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    SGShapeGlass(glass, 24.0, NO);
    glass.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

    UIImageView *iconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"waveform.path.ecg"]];
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    iconView.tintColor = UIColor.systemGreenColor;
    iconView.contentMode = UIViewContentModeScaleAspectFit;

    UILabel *titleLabel = [UILabel new];
    titleLabel.translatesAutoresizingMaskIntoConstraints = NO;
    titleLabel.text = _titleText;
    titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle3];
    titleLabel.textColor = UIColor.labelColor;
    titleLabel.textAlignment = NSTextAlignmentCenter;
    titleLabel.numberOfLines = 0;

    UILabel *bodyLabel = [UILabel new];
    bodyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    bodyLabel.text = _messageText;
    bodyLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    bodyLabel.textColor = UIColor.secondaryLabelColor;
    bodyLabel.textAlignment = NSTextAlignmentCenter;
    bodyLabel.numberOfLines = 0;

    UIButtonConfiguration *primaryCfg = [UIButtonConfiguration filledButtonConfiguration];
    primaryCfg.title = @"Switch to Crossfade";
    primaryCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    primaryCfg.baseBackgroundColor = UIColor.systemGreenColor;
    primaryCfg.baseForegroundColor = UIColor.blackColor;
    __weak typeof(self) weakSelf = self;
    UIButton *primaryBtn = [UIButton buttonWithConfiguration:primaryCfg primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        void (^cb)(void) = strongSelf->_onSwitch;
        [strongSelf dismissViewControllerAnimated:YES completion:^{
            if (cb) cb();
        }];
    }]];
    primaryBtn.translatesAutoresizingMaskIntoConstraints = NO;

    UIButtonConfiguration *cancelCfg = [UIButtonConfiguration tintedButtonConfiguration];
    cancelCfg.title = @"Keep Playing";
    cancelCfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    cancelCfg.baseBackgroundColor = UIColor.secondarySystemFillColor;
    cancelCfg.baseForegroundColor = UIColor.labelColor;
    UIButton *cancelBtn = [UIButton buttonWithConfiguration:cancelCfg primaryAction:[UIAction actionWithHandler:^(__kindof UIAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf dismissViewControllerAnimated:YES completion:nil];
    }]];
    cancelBtn.translatesAutoresizingMaskIntoConstraints = NO;

    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[iconView, titleLabel, bodyLabel, primaryBtn, cancelBtn]];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 12.0;
    stack.alignment = UIStackViewAlignmentFill;
    [stack setCustomSpacing:18.0 afterView:bodyLabel];
    [card addSubview:stack];

    [NSLayoutConstraint activateConstraints:@[
        [card.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:16.0],
        [card.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16.0],
        [card.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16.0],
        [card.bottomAnchor constraintLessThanOrEqualToAnchor:self.view.safeAreaLayoutGuide.bottomAnchor constant:-16.0],
        [iconView.heightAnchor constraintEqualToConstant:34.0],
        [primaryBtn.heightAnchor constraintEqualToConstant:48.0],
        [cancelBtn.heightAnchor constraintEqualToConstant:44.0],
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:22.0],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:20.0],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-20.0],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-20.0]
    ]];
}

@end

void SGAutoMixPresentFallbackPrompt(SGAutoMixEngineResult *result, void (^onSwitchToCrossfade)(void)) {
    if (!result) return;
    dispatch_block_t present = ^{
        UIViewController *top = SGTopController();
        if (!top || top.presentedViewController) return;

        NSString *title = result.status == SGAutoMixPreflightInsufficientTracks
            ? @"Not Enough Songs for AutoMix"
            : @"Low AutoMix Compatibility";
        NSString *msg = result.userMessage ?: @"This queue may not blend cleanly with AutoMix. Switch to Crossfade?";

        if (@available(iOS 26, *)) {
            if (NSClassFromString(@"UIGlassEffect")) {
                SGAutoMixFallbackSheetController *sheet = [[SGAutoMixFallbackSheetController alloc] initWithTitle:title message:msg onSwitch:onSwitchToCrossfade];
                UISheetPresentationController *sp = sheet.sheetPresentationController;
                if (sp) {
                    sp.detents = @[UISheetPresentationControllerDetent.mediumDetent];
                    sp.prefersGrabberVisible = YES;
                }
                [top presentViewController:sheet animated:YES completion:nil];
                return;
            }
        }

        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
        alert.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        [alert addAction:[UIAlertAction actionWithTitle:@"Switch to Crossfade" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            if (onSwitchToCrossfade) onSwitchToCrossfade();
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"Keep Playing" style:UIAlertActionStyleCancel handler:nil]];
        [top presentViewController:alert animated:YES completion:nil];
    };

    if (NSThread.isMainThread) present();
    else dispatch_async(dispatch_get_main_queue(), present);
}
