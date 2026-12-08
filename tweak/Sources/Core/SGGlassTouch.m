#import "SGGlassTouch.h"
#import "SGLegacyGlass.h"
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <objc/runtime.h>

@interface SGGlassTouch : UIGestureRecognizer <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIView *host, *pane, *touched;
@property (nonatomic, weak) NSHashTable<UIView *> *controls;
@end

@implementation SGGlassTouch {
    __weak UITouch *_finger;
    CGPoint _start;
    CAGradientLayer *_light;
    NSHashTable<UIView *> *_movingPeers;
}
- (instancetype)init {
    if (!(self = [super initWithTarget:nil action:NULL])) return nil;
    self.cancelsTouchesInView = self.delaysTouchesBegan = self.delaysTouchesEnded = NO;
    self.delegate = self;
    return self;
}
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)other { return NO; }
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other { return YES; }
- (void)move:(CGPoint)delta held:(BOOL)held spring:(BOOL)spring {
    CATransform3D transform = CATransform3DIdentity;
    if (held && !UIAccessibilityIsReduceMotionEnabled()) {
        CGSize size = self.host.bounds.size;
        CGFloat scale = MIN(1.08, 1 + 15 / MAX(1, MAX(size.width, size.height)));
        transform = CATransform3DMakeScale(scale, scale, 1);
        transform.m41 = 12 * delta.x / (MAX(1, size.width) + fabs(delta.x));
        transform.m42 = 12 * delta.y / (MAX(1, size.height) + fabs(delta.y));
    }
    [self apply:transform to:self.host.layer held:held spring:spring];
    for (UIView *peer in _movingPeers) [self apply:transform to:peer.layer held:held spring:spring];
}
- (void)apply:(CATransform3D)transform to:(CALayer *)layer held:(BOOL)held spring:(BOOL)spring {
    if (spring && !UIAccessibilityIsReduceMotionEnabled()) {
        CASpringAnimation *animation = [CASpringAnimation animationWithKeyPath:@"sublayerTransform"];
        animation.mass = held ? 1.36 : 2;
        animation.stiffness = held ? 568 : 460;
        animation.damping = held ? 39.7 : 21.8;
        animation.fromValue = [NSValue valueWithCATransform3D:(layer.presentationLayer ?: layer).sublayerTransform];
        animation.toValue = [NSValue valueWithCATransform3D:transform];
        animation.duration = animation.settlingDuration;
        [layer addAnimation:animation forKey:@"sg.glasstouch"];
    } else [layer removeAnimationForKey:@"sg.glasstouch"];
    layer.sublayerTransform = transform;
}
- (void)finishWithSpring:(BOOL)spring {
    if (!_light) return;
    [self move:CGPointZero held:NO spring:spring];
    [_light removeFromSuperlayer];
    _light = nil;
    _movingPeers = nil;
    _finger = nil;
}
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (_finger || !self.host || ![self paneVisible] ||
        ([self.view isKindOfClass:UIControl.class] && !((UIControl *)self.view).enabled)) return;
    UITouch *finger = touches.anyObject;
    if (self.controls) {
        BOOL accepts = NO;
        _movingPeers = [NSHashTable weakObjectsHashTable];
        for (UIView *peer in self.controls) {
            if ([finger.view isDescendantOfView:peer] && (![peer isKindOfClass:UIControl.class] || ((UIControl *)peer).enabled)) accepts = YES;
            if (peer != self.host && peer.window == self.host.window) [_movingPeers addObject:peer];
        }
        if (!accepts) return;
    }
    _finger = finger;
    _start = [_finger locationInView:self.host];
    _light = [CAGradientLayer layer];
    _light.type = kCAGradientLayerRadial;
    _light.startPoint = CGPointMake(0.5,0.5);
    _light.endPoint = CGPointMake(1,1);
    _light.colors = @[(id)[UIColor colorWithWhite:1 alpha:0.1].CGColor, (id)[UIColor colorWithWhite:1 alpha:0].CGColor];
    _light.bounds = CGRectMake(0,0,300,300);
    _light.actions = @{@"position":NSNull.null};
    _light.position = [_finger locationInView:self.pane];
    [self.pane.layer addSublayer:_light];
    [self move:CGPointZero held:YES spring:YES];
}
- (BOOL)paneVisible { return self.pane.window && !self.pane.hidden && self.pane.alpha > 0.01; }
- (void)touchesMoved:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    if (!_finger || ![touches containsObject:_finger]) return;
    if (![self paneVisible]) { [self finishWithSpring:NO]; return; }
    for (UIView *v = _finger.view; v; v = v.superview) if ([v isKindOfClass:UIScrollView.class]) {
        UIGestureRecognizerState state = ((UIScrollView *)v).panGestureRecognizer.state;
        if (state == UIGestureRecognizerStateBegan || state == UIGestureRecognizerStateChanged) {
            [self finishWithSpring:YES];
            self.state = UIGestureRecognizerStateFailed;
            return;
        }
    }
    CGPoint p = [_finger locationInView:self.host];
    [self move:CGPointMake(p.x - _start.x, p.y - _start.y) held:YES spring:NO];
    _light.position = [_finger locationInView:self.pane];
}
- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { if ([touches containsObject:_finger]) [self finishWithSpring:self.paneVisible]; }
- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event { [self finishWithSpring:self.paneVisible]; }
- (void)reset { [self finishWithSpring:self.paneVisible]; }
@end

static char kTouch;
void SGGlassSyncTouch(UIView *pane) {
    SGGlassTouch *touch = objc_getAssociatedObject(pane, &kTouch);
    if (!touch) return;
    UIView *target = SGGlassTouchEnabled(pane) ? touch.touched : nil;
    if (target == touch.view) return;
    [touch finishWithSpring:NO];
    [touch.view removeGestureRecognizer:touch];
    [target addGestureRecognizer:touch];
}
void SGGlassDetachTouch(UIView *pane) {
    SGGlassTouch *touch = objc_getAssociatedObject(pane, &kTouch);
    if (!touch) return;
    [touch finishWithSpring:NO];
    [touch.view removeGestureRecognizer:touch];
    objc_setAssociatedObject(pane, &kTouch, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

void SGGlassInteractiveGroup(UIView *touched, UIView *host, UIView *pane, NSHashTable<UIView *> *controls) {
    if (!touched || ![pane isKindOfClass:SGLegacyGlassView.class]) return;
    SGGlassTouch *touch = objc_getAssociatedObject(pane, &kTouch);
    if (!touch) {
        touch = [SGGlassTouch new];
        touch.pane = pane;
        objc_setAssociatedObject(pane, &kTouch, touch, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    touch.host = host;
    touch.controls = controls;
    touch.touched = touched;
    SGGlassSyncTouch(pane);
}

void SGGlassInteractiveVia(UIView *touched, UIView *host, UIView *pane) {
    SGGlassInteractiveGroup(touched, host, pane, nil);
}

void SGGlassInteractive(UIView *host, UIView *pane) {
    if (!((SGGlassTouch *)objc_getAssociatedObject(pane, &kTouch)).touched) SGGlassInteractiveVia(host, host, pane);
}
