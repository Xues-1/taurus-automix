#import "Core/SGCore.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"
#import "Navbar.h"

static NSHashTable<UITouch *> *sg_touches;
BOOL SGRLegacyNowPlayingHeld(void) { return sg_touches.count != 0; }

%hook UIWindow
- (void)sendEvent:(UIEvent *)event {
    if (event.type == UIEventTypeTouches) {
        BOOL measured = NO;
        CGRect card = CGRectNull;
        for (UITouch *touch in event.allTouches) {
            if (touch.window != (UIWindow *)self) continue;
            if (touch.phase == UITouchPhaseBegan) {
                if (!measured) {
                    card = SGRLegacyNowPlayingTouchRect((UIView *)self);
                    measured = YES;
                }
                if (CGRectContainsPoint(card,[touch locationInView:(UIView *)self])) [sg_touches addObject:touch];
            } else if (touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled) {
                [sg_touches removeObject:touch];
            }
        }
    }
    %orig;
}
%end

%ctor {
    if (!SGRedesignedUI() || !SGBelowiOS26()) return;
    sg_touches = [NSHashTable weakObjectsHashTable];
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil
        usingBlock:^(NSNotification *note) { [sg_touches removeAllObjects]; }];
}
