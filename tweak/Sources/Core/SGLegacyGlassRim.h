#import <UIKit/UIKit.h>

static inline CAGradientLayer *SGLegacyRimStroke(CGFloat start, CGFloat middle, CGFloat end, CGFloat width) {
    CAGradientLayer *light = [CAGradientLayer layer];
    light.startPoint = CGPointZero;
    light.endPoint = CGPointMake(1, 1);
    light.colors = @[(id)[UIColor colorWithWhite:1 alpha:start].CGColor,
                     (id)[UIColor colorWithWhite:1 alpha:middle].CGColor,
                     (id)[UIColor colorWithWhite:1 alpha:middle].CGColor,
                     (id)[UIColor colorWithWhite:1 alpha:end].CGColor];
    light.locations = @[@0, @0.46, @0.54, @1];
    CAShapeLayer *stroke = [CAShapeLayer layer];
    stroke.lineWidth = width;
    stroke.fillColor = nil;
    stroke.strokeColor = UIColor.whiteColor.CGColor;
    light.mask = stroke;
    return light;
}

static inline CALayer *SGLegacyDirectionalRim(void) {
    CALayer *rim = [CALayer layer];
    rim.opacity = 0.56;
    [rim addSublayer:SGLegacyRimStroke(0.18, 0.18, 0.18, 0.48)];
    [rim addSublayer:SGLegacyRimStroke(0.80, 0.035, 0.76, 0.58)];
    [rim addSublayer:SGLegacyRimStroke(0.30, 0.008, 0.28, 0.40)];
    return rim;
}

static inline void SGLegacyLayoutRim(CALayer *rim, CGRect bounds, CGFloat radius) {
    rim.frame = bounds;
    UIBezierPath *path = MIN(bounds.size.width, bounds.size.height) < 1 ? nil :
        [UIBezierPath bezierPathWithRoundedRect:CGRectInset(rim.bounds, 0.5, 0.5) cornerRadius:MAX(0, radius - 0.5)];
    for (CALayer *light in rim.sublayers) {
        light.frame = rim.bounds;
        light.mask.frame = light.bounds;
        ((CAShapeLayer *)light.mask).path = path.CGPath;
    }
}
