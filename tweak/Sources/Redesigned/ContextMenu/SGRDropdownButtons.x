#import "Core/SGCore.h"
#import "SGRDropdownController.h"

static char kButtonOverlay;

@interface SGRDropdownButton : UIControl
@property(nonatomic, weak) UIButton *button;
@property(nonatomic) BOOL accessible, interaction;
- (void)open;
@end
@implementation SGRDropdownButton
- (void)open { if (self.button.enabled) SGRDropdownPresent(self.button, self, self.button.menu, nil); }
- (BOOL)accessibilityActivate { if (!self.enabled) return NO; [self open]; return YES; }
@end

static void update(UIButton *button) {
    SGRDropdownButton *overlay = objc_getAssociatedObject(button, &kButtonOverlay);
    if (!overlay && !button.showsMenuAsPrimaryAction) return;
    if ([button conformsToProtocol:@protocol(SGRDropdownSessionSource)]) return;
    if (!button.window || !SGRDropdownSupports(button.menu)) {
        if (!overlay) return;
        button.isAccessibilityElement = overlay.accessible;
        button.contextMenuInteractionEnabled = overlay.interaction;
        [overlay removeFromSuperview];
        objc_setAssociatedObject(button, &kButtonOverlay, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        button.showsMenuAsPrimaryAction = YES;
        return;
    }
    if (!overlay) {
        overlay = [SGRDropdownButton new];
        overlay.button = button;
        overlay.accessible = button.isAccessibilityElement;
        overlay.interaction = button.isContextMenuInteractionEnabled;
        overlay.isAccessibilityElement = YES;
        overlay.accessibilityTraits = UIAccessibilityTraitButton;
        [overlay addTarget:overlay action:@selector(open) forControlEvents:UIControlEventTouchUpInside | UIControlEventPrimaryActionTriggered];
        objc_setAssociatedObject(button, &kButtonOverlay, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [button addSubview:overlay];
    }
    if (button.showsMenuAsPrimaryAction) button.showsMenuAsPrimaryAction = NO;
    if (button.contextMenuInteractionEnabled) button.contextMenuInteractionEnabled = NO;
    button.isAccessibilityElement = NO;
    overlay.enabled = button.enabled;
    overlay.accessibilityLabel = button.accessibilityLabel ?: button.currentTitle ?: SGL(@"menu.dropdown.title", @"Menu");
    overlay.frame = button.bounds;
    if (button.subviews.lastObject != overlay) [button bringSubviewToFront:overlay];
}

%hook UIButton
- (void)didMoveToWindow {
    %orig;
    update(self);
}
- (void)layoutSubviews {
    %orig;
    update(self);
}
- (void)setMenu:(UIMenu *)menu {
    %orig;
    [self setNeedsLayout];
}
%end

%hook UIDeferredMenuElement
+ (instancetype)elementWithProvider:(SGRMenuProvider)provider {
    UIDeferredMenuElement *element = %orig;
    SGRDropdownCapture(element, provider, YES);
    return element;
}
+ (instancetype)elementWithUncachedProvider:(SGRMenuProvider)provider {
    UIDeferredMenuElement *element = %orig;
    SGRDropdownCapture(element, provider, NO);
    return element;
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    %init;
}
