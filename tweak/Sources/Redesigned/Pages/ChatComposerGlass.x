#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPass.h"
#import "Redesigned/Kit/SGRSurface.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"

static __weak UIView *composer;
static CGFloat appliedShift;

static void moveComposer(UIView *element) {
    if (element != composer) {
        if (composer && appliedShift) {
            CGAffineTransform t = composer.transform;
            t.ty -= appliedShift;
            composer.transform = t;
        }
        composer = element;
        appliedShift = 0;
    }
    if (!element.window) return;
    CGFloat shift = 0;
    UIView *glass = SGRInlineGlassSource(&shift);
    CGRect base = [element convertRect:element.bounds toView:element.window];
    CGRect bar = SGRLegacyNowPlayingTouchRect(element.window);
    if (glass.window != element.window || CGRectIsNull(bar) ||
        fabs(CGRectGetMaxY(base) - appliedShift - (CGRectGetMinY(bar) - shift)) > 60) shift = 0;
    if (shift != appliedShift) {
        CGAffineTransform t = element.transform;
        t.ty += shift - appliedShift;
        appliedShift = shift;
        element.transform = t;
    }
}

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    Class container = NSClassFromString(@"_TtCOE15Campfire_ECMKitO19LegacyUI_ECMCoreKit10Components18MessageComposeView27MessageComposeViewContainer");
    SGRPassView(container, ^(UIView *view) {
        if (view == composer && !view.window) moveComposer(nil);
    });
    SGRPassController(NSClassFromString(@"Campfire_ChatPageImpl.ChatPageViewController"), ^(UIViewController *c) {
        static char key;
        UIView *field = SGFindRemembered(c.viewIfLoaded, &key, ^BOOL(UIView *v) {
            return [v.accessibilityIdentifier isEqual:@"Components.UI.MessageComposeView.inputField"];
        });
        if (!field.window) return;
        SGRSurfaceIn(field, 24);
        for (UIView *up = field; up && up != c.view; up = up.superview)
            if ([up isKindOfClass:container]) { moveComposer(up); break; }
    });
    SGRPassController(NSClassFromString(@"_TtC18NowPlaying_BarImpl36NowPlayingBarContainerViewController"), ^(UIViewController *bar) {
        if (composer && composer.window == bar.viewIfLoaded.window) moveComposer(composer);
    });
}
