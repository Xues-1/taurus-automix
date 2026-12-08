#import "Core/SGCore.h"
#import "Core/SGGlassThumb.h"
#import "Settings/SGPage.h"

static Class equalizer;
static BOOL eligible(UIControl *toggle) {
    if (!toggle.window || !SGUseLegacyGlass()) return NO;
    if ([toggle.accessibilityIdentifier isEqualToString:@"PreferenceRowSwitch.Switch"]) return YES;
    for (UIResponder *owner = toggle.nextResponder; owner; owner = owner.nextResponder) {
        if (equalizer && [owner isKindOfClass:equalizer]) return YES;
        if ([owner isKindOfClass:UIViewController.class]) return [owner isKindOfClass:SGPage.class];
    }
    return NO;
}

static char kSettingsSlider;
static void updateSlider(UISlider *slider) {
    if (eligible(slider)) {
        objc_setAssociatedObject(slider, &kSettingsSlider, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SGGlassThumbAttach(slider, CGSizeMake(34, 22));
    } else if (objc_getAssociatedObject(slider, &kSettingsSlider)) {
        objc_setAssociatedObject(slider, &kSettingsSlider, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        SGGlassThumbDetach(slider);
    }
}

%hook UISlider
- (void)didMoveToWindow {
    %orig;
    updateSlider(self);
}
- (void)layoutSubviews {
    %orig;
    updateSlider(self);
}
%end

%hook UISwitch
- (void)didMoveToWindow {
    %orig;
    if (eligible(self)) SGGlassSwitchAttach(self); else SGGlassSwitchDetach(self);
}
- (void)layoutSubviews {
    %orig;
    if (eligible(self)) SGGlassSwitchAttach(self); else SGGlassSwitchDetach(self);
}
- (void)setOn:(BOOL)on animated:(BOOL)animated {
    %orig;
    if (eligible(self)) SGGlassSwitchAttach(self);
}
- (void)setAccessibilityIdentifier:(NSString *)identifier {
    %orig;
    if (eligible(self)) SGGlassSwitchAttach(self); else SGGlassSwitchDetach(self);
}
- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    return %orig || SGGlassSwitchContains(self, point);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26() || !SGFlag(SGKeyLegacyGlass, NO)) return;
    equalizer = NSClassFromString(@"SPTEqualizerSwitchTableViewCell");
    %init;
}
