#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRPlayingColour.h"
#import "Redesigned/Kit/SGRTokens.h"
#import "Library.h"

@interface SGRLibraryWash : UIView
@end
@implementation SGRLibraryWash
+ (Class)layerClass { return CAGradientLayer.class; }
@end

static char washKey;
static void paint(UIView *header) {
    UIColor *color = [SGRPalette playingColour];
    SGRLibraryWash *wash = objc_getAssociatedObject(header, &washKey);
    if (!color) {
        [wash removeFromSuperview];
        objc_setAssociatedObject(header, &washKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return;
    }
    if (!wash) {
        wash = [[SGRLibraryWash alloc] initWithFrame:header.bounds];
        wash.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        wash.userInteractionEnabled = NO;
        wash.accessibilityElementsHidden = YES;
        [header insertSubview:wash atIndex:0];
        objc_setAssociatedObject(header, &washKey, wash, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CAGradientLayer *layer = (CAGradientLayer *)wash.layer;
    if (layer.colors) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"colors"];
        fade.fromValue = layer.colors;
        fade.duration = SGRCrossfade;
        [layer addAnimation:fade forKey:@"colors"];
    }
    layer.colors = @[(id)color.CGColor, (id)[color colorWithAlphaComponent:0].CGColor];
}

%hook _TtC28YourLibrary_YourLibraryXImpl21YourLibraryHeaderView
- (void)didMoveToWindow {
    %orig;
    UIView *header = (UIView *)self;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center removeObserver:header name:SGRPlayingColourDidChangeNotification object:nil];
    if (!header.window) return;
    [center addObserver:header selector:@selector(sgr_playingColourChanged:) name:SGRPlayingColourDidChangeNotification object:nil];
    paint(header);
}
%new
- (void)sgr_playingColourChanged:(NSNotification *)note { paint((UIView *)self); }
%end

%ctor {
    if (!SGRedesignedUI() || !SGHidden(SGRKeyLibraryPlayingColour)) return;
    %init;
}
