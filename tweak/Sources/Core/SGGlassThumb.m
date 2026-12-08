#import "SGGlassThumb.h"
#import "SGGlass.h"
#import <objc/runtime.h>

static char kFace, kPane, kNativeMask;

@interface SGThumbFace : UIView <UIGestureRecognizerDelegate>
@property(nonatomic, weak) UIControl *control;
@property(nonatomic) CGSize thumbSize;
@property(nonatomic) CGPoint contact;
@property(nonatomic) BOOL tracking;
@property(nonatomic) BOOL extendedTap, beganOn;
@property(nonatomic, strong) UIView *knob;
@property(nonatomic, strong) UIView *lens;
@property(nonatomic, strong) UIImage *spacer;
@property(nonatomic, strong) UIImage *normalImage, *heldImage;
@property(nonatomic, strong) UIGestureRecognizer *pressGesture;
@property(nonatomic) BOOL clipped;
- (void)sync;
@end

@implementation SGThumbFace
- (instancetype)initWithControl:(UIControl *)control {
    if (!(self = [super initWithFrame:control.bounds])) return nil;
    self.control = control;
    self.clipped = control.clipsToBounds;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    _knob = [UIView new];
    _knob.layer.cornerCurve = kCACornerCurveContinuous;
    [self addSubview:_knob];
    _lens = SGGlassFor(_knob, &kPane);
    UILongPressGestureRecognizer *press = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(press:)];
    press.minimumPressDuration = 0;
    press.allowableMovement = CGFLOAT_MAX;
    press.cancelsTouchesInView = NO;
    press.delaysTouchesEnded = NO;
    press.delegate = self;
    self.pressGesture = press;
    [control addGestureRecognizer:press];
    [control addTarget:self action:@selector(sync) forControlEvents:UIControlEventValueChanged];
    return self;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}
- (void)press:(UILongPressGestureRecognizer *)press {
    BOOL wasTracking = self.tracking;
    self.contact = [press locationInView:self.control];
    self.tracking = press.state == UIGestureRecognizerStateBegan || press.state == UIGestureRecognizerStateChanged;
    UISwitch *toggle = [self.control isKindOfClass:UISwitch.class] ? (id)self.control : nil;
    if (press.state == UIGestureRecognizerStateBegan) {
        self.extendedTap = toggle && !CGRectContainsPoint(toggle.bounds, self.contact);
        self.beganOn = toggle.on;
    }
    if (self.extendedTap && press.state == UIGestureRecognizerStateEnded && CGRectContainsPoint(self.frame, self.contact)) {
        BOOL beganOn = self.beganOn;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!toggle.enabled || !toggle.window || toggle.on != beganOn) return;
            [toggle setOn:!beganOn animated:YES];
            [toggle sendActionsForControlEvents:UIControlEventValueChanged];
        });
    }
    if (wasTracking == self.tracking || UIAccessibilityIsReduceMotionEnabled()) [self sync];
    else [UIView animateWithDuration:self.tracking ? 0.4 : 0.6 delay:0 usingSpringWithDamping:self.tracking ? 0.6 : 0.7 initialSpringVelocity:0
                             options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{ [self sync]; } completion:nil];
}
- (void)sync {
    UIControl *control = self.control;
    BOOL lifted = self.tracking && !UIAccessibilityIsReduceTransparencyEnabled();
    CGPoint center;
    if ([control isKindOfClass:UISlider.class]) {
        UISlider *slider = (UISlider *)control;
        self.frame = self.superview.bounds;
        if (self.superview == slider) {
            CGRect rect = [slider thumbRectForBounds:slider.bounds trackRect:[slider trackRectForBounds:slider.bounds] value:slider.value];
            center = CGPointMake(CGRectGetMidX(rect), CGRectGetMidY(rect));
        } else center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    } else {
        UISwitch *toggle = (UISwitch *)control;
        CGSize track = CGSizeMake(63, 28);
        CGRect frame = CGRectMake(CGRectGetMaxX(toggle.bounds) - track.width, round(CGRectGetMidY(toggle.bounds)-track.height/2), track.width, track.height);
        if (!CGRectEqualToRect(self.frame, frame)) self.frame = frame;
        BOOL right = toggle.on != (toggle.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft);
        CGFloat end = self.thumbSize.width / 2 + 2;
        CGFloat x = right ? CGRectGetWidth(self.bounds) - end : end;
        if (self.tracking) x = MAX(end, MIN(CGRectGetWidth(self.bounds) - end, self.contact.x-frame.origin.x));
        center = CGPointMake(x, CGRectGetMidY(self.bounds));
        self.layer.cornerRadius = CGRectGetHeight(self.bounds) / 2;
        self.backgroundColor = toggle.on ? toggle.onTintColor ?: UIColor.systemGreenColor : UIColor.darkGrayColor;
        self.alpha = toggle.enabled ? 1 : 0.5;
    }
    self.knob.bounds = (CGRect){CGPointZero, self.thumbSize};
    self.knob.center = center;
    self.knob.layer.cornerRadius = self.thumbSize.height / 2;
    self.knob.backgroundColor = lifted ? UIColor.clearColor : UIColor.whiteColor;
    self.lens.hidden = !lifted;
    self.lens.frame = self.knob.bounds;
    SGShapeGlass(self.lens, self.thumbSize.height / 2, YES);
    self.knob.transform = lifted && !UIAccessibilityIsReduceMotionEnabled() ? CGAffineTransformMakeScale(1.55, 1.55) : CGAffineTransformIdentity;
}
@end

static SGThumbFace *face(UIControl *control, CGSize size) {
    SGThumbFace *face = objc_getAssociatedObject(control, &kFace);
    if (!face) {
        face = [[SGThumbFace alloc] initWithControl:control];
        objc_setAssociatedObject(control, &kFace, face, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [control addSubview:face];
    }
    face.thumbSize = size;
    return face;
}

void SGGlassSwitchAttach(UISwitch *toggle) {
    if (!SGUseLegacyGlass()) { SGGlassSwitchDetach(toggle); return; }
    SGThumbFace *visual = face(toggle, CGSizeMake(37, 24));
    // A transparent native track would take its hit target away. Mask only its drawing.
    for (UIView *child in toggle.subviews) if (child != visual && !child.layer.mask) {
        CALayer *mask = [CALayer layer];
        child.layer.mask = mask;
        objc_setAssociatedObject(child, &kNativeMask, mask, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    toggle.clipsToBounds = NO;
    [visual sync];
}

static void detach(SGThumbFace *visual, UIControl *control) {
    [control removeTarget:visual action:@selector(sync) forControlEvents:UIControlEventValueChanged];
    [control removeGestureRecognizer:visual.pressGesture];
    [visual removeFromSuperview];
    objc_setAssociatedObject(control, &kFace, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void SGGlassSwitchDetach(UISwitch *toggle) {
    SGThumbFace *visual = objc_getAssociatedObject(toggle, &kFace);
    if (!visual) return;
    for (UIView *child in toggle.subviews) {
        CALayer *mask = objc_getAssociatedObject(child, &kNativeMask);
        if (mask && child.layer.mask == mask) child.layer.mask = nil;
        if (mask) objc_setAssociatedObject(child, &kNativeMask, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    toggle.clipsToBounds = visual.clipped;
    detach(visual, toggle);
}

BOOL SGGlassSwitchContains(UISwitch *toggle, CGPoint point) {
    SGThumbFace *visual = objc_getAssociatedObject(toggle, &kFace);
    return visual && CGRectContainsPoint(visual.frame, point);
}

static UIImageView *imageHost(UIView *root, UIImage *spacer) {
    if ([root isKindOfClass:UIImageView.class] && ((UIImageView *)root).image == spacer) return (UIImageView *)root;
    for (UIView *child in root.subviews) {
        UIImageView *found = imageHost(child, spacer);
        if (found) return found;
    }
    return nil;
}

void SGGlassThumbDetach(UISlider *slider) {
    SGThumbFace *visual = objc_getAssociatedObject(slider, &kFace);
    if (!visual) return;
    if ([slider thumbImageForState:UIControlStateNormal] == visual.spacer) [slider setThumbImage:visual.normalImage forState:UIControlStateNormal];
    if ([slider thumbImageForState:UIControlStateHighlighted] == visual.spacer) [slider setThumbImage:visual.heldImage forState:UIControlStateHighlighted];
    detach(visual, slider);
}

void SGGlassThumbAttach(UISlider *slider, CGSize size) {
    if (!SGUseLegacyGlass()) { SGGlassThumbDetach(slider); return; }
    SGThumbFace *visual = face(slider, size);
    if (!visual.spacer) {
        visual.spacer = [[[UIGraphicsImageRenderer alloc] initWithSize:size] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {}];
    }
    for (NSNumber *state in @[@(UIControlStateNormal), @(UIControlStateHighlighted)]) {
        UIImage *image = [slider thumbImageForState:state.unsignedIntegerValue];
        if (image != visual.spacer) {
            if (state.unsignedIntegerValue == UIControlStateNormal) visual.normalImage = image; else visual.heldImage = image;
            [slider setThumbImage:visual.spacer forState:state.unsignedIntegerValue];
        }
    }
    UIImageView *host = imageHost(slider, visual.spacer);
    if (host && visual.superview != host) {
        host.clipsToBounds = NO;
        [host addSubview:visual];
    }
    [visual sync];
}
