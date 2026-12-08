#import "SGLegacyGlass.h"
#import "SGLegacyGlassRim.h"
#import "SGGlassTouch.h"
#import "SGUIMode.h"
#import <objc/message.h>

typedef struct { CGPoint from; struct { CGFloat x, y, z; } to; } SGVertex;
typedef struct { uint32_t indices[4]; float weights[4]; } SGFace;

static id makeFilter(NSString *type, NSString *key, id value) {
    Class cls = NSClassFromString(@"CAFilter");
    SEL make = NSSelectorFromString(@"filterWithType:");
    if (![cls respondsToSelector:make]) return nil;
    id filter = ((id (*)(id, SEL, id))objc_msgSend)(cls, make, type);
    [filter setValue:value forKey:key];
    return [filter valueForKey:key] ? filter : nil;
}

static const CGFloat kRegularBlur = 2, kClearBlur = 1.2;

static BOOL installFilters(CALayer *layer, CGFloat radius, BOOL clear) {
    static const float matrix[20] = {
        2.6705,-1.1088,-0.1117,0,0.05, -0.3295,1.8914,-0.1119,0,0.05,
        -0.3297,-1.1084,2.8881,0,0.05, 0,0,0,1,0
    };
    @try {
        id blur = makeFilter(@"gaussianBlur", @"inputRadius", @(clear ? kClearBlur : radius));
        if (!blur) return NO;
        id color = clear ? nil : makeFilter(@"colorMatrix", @"inputColorMatrix",
            [NSValue valueWithBytes:matrix objCType:"{CAColorMatrix=ffffffffffffffffffff}"]);
        if (!clear && !color) return NO;
        layer.filters = clear ? @[blur] : @[color, blur];
        return layer.filters.count == (clear ? 1u : 2u);
    } @catch (NSException *exception) { return NO; }
}

// Regular's matrix follows Telegram-iOS (GPLv2); the rim band, decay and strength
// follow adaptive_liquid_glass's measured regularDark lens (MIT), as in the upstream material.
// Normalized source coordinates sample inward along the rounded edge's normal.
// The disposable probe needs just one quad; real panes resolve the lens around the rim.
static BOOL installMesh(CALayer *layer, CGSize size, CGFloat radius, NSUInteger cells) {
    @try {
        Class cls = NSClassFromString(@"CAMutableMeshTransform");
        SEL make = NSSelectorFromString(@"meshTransformWithVertexCount:vertices:faceCount:faces:depthNormalization:");
        if (![cls respondsToSelector:make] || ![layer respondsToSelector:NSSelectorFromString(@"setMeshTransform:")]) return NO;
        NSUInteger stride = cells + 1;
        SGVertex vertices[stride * stride];
        SGFace faces[cells * cells];
        for (NSUInteger j = 0; j <= cells; j++) for (NSUInteger i = 0; i <= cells; i++) {
            CGFloat u = (CGFloat)i / cells, v = (CGFloat)j / cells;
            CGFloat x = (u - 0.5) * size.width, y = (v - 0.5) * size.height;
            CGFloat qx = fabs(x) - size.width / 2 + radius, qy = fabs(y) - size.height / 2 + radius;
            CGFloat length = hypot(MAX(0, qx), MAX(0, qy));
            CGFloat nx = length ? MAX(0, qx) / length : qx > qy;
            CGFloat ny = length ? MAX(0, qy) / length : qy >= qx;
            CGFloat depth = MAX(0, radius - length - MIN(0, MAX(qx, qy)));
            CGFloat band = MIN(18.83, radius * 0.8);
            CGFloat shift = depth < band ? 2.63 * band * MIN(1, MIN(size.width, size.height) / 77.58)
                * (exp(-depth / (5.90 * band / 18.83)) - exp(-18.83 / 5.90)) / (1 - exp(-18.83 / 5.90)) : 0;
            vertices[j * stride + i] = (SGVertex){{u - copysign(nx * shift, x) / size.width,
                                                   v - copysign(ny * shift, y) / size.height}, {u, v, 0}};
            if (i < cells && j < cells) {
                uint32_t a = (uint32_t)(j * stride + i), d = a + (uint32_t)stride;
                faces[j * cells + i] = (SGFace){{a, a+1, d+1, d}, {0,0,0,0}};
            }
        }
        id mesh = ((id (*)(id, SEL, NSUInteger, SGVertex *, NSUInteger, SGFace *, id))objc_msgSend)(
            cls, make, stride * stride, vertices, cells * cells, faces, @"none");
        if (!mesh) return NO;
        [layer setValue:mesh forKey:@"meshTransform"];
        return [layer valueForKey:@"meshTransform"] != nil;
    } @catch (NSException *exception) { return NO; }
}

static CALayer *newBackdrop(void) {
    @try {
        CALayer *layer = [NSClassFromString(@"CABackdropLayer") layer];
        return installFilters(layer, kRegularBlur, NO) ? layer : nil;
    } @catch (NSException *exception) { return nil; }
}

static BOOL capable;

BOOL SGLegacyGlassAvailable(void) {
    if (!SGBelowiOS26() || !SGRedesignedUI()) return NO;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        CALayer *probe = newBackdrop();
        probe.bounds = CGRectMake(0, 0, 4, 4);
        capable = probe && installMesh(probe, probe.bounds.size, 0, 1);
    });
    return capable;
}

@implementation SGLegacyGlassView {
    CALayer *_backdrop, *_rim;
    UIVisualEffectView *_blur;
    BOOL _solid;
    CGSize _meshSize;
    CGFloat _meshRadius;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    if (!SGLegacyGlassAvailable()) return nil;
    if (!(_backdrop = newBackdrop())) { capable = NO; return nil; }
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.clipsToBounds = YES;
    _blurRadius = kRegularBlur;
    [self.layer addSublayer:_backdrop];
    _contentView = [[UIView alloc] initWithFrame:self.bounds];
    _contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    [self addSubview:_contentView];
    _rim = SGLegacyDirectionalRim();
    [self.layer addSublayer:_rim];
    return self;
}
- (void)willMoveToSuperview:(UIView *)superview {
    if (!superview) SGGlassDetachTouch(self);
    [super willMoveToSuperview:superview];
}
- (void)useBlur {
    capable = NO;
    SGGlassDetachTouch(self);
    [_backdrop removeFromSuperlayer];
    [_rim removeFromSuperlayer];
    _backdrop = nil;
    _rim = nil;
    UIVisualEffectView *blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
    blur.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    blur.frame = self.bounds;
    [self insertSubview:blur atIndex:0];
    _blur = blur;
    blur.hidden = _solid;
}
- (void)setSolidFill:(UIColor *)fill {
    BOOL restoring = _solid && !fill;
    _solid = fill != nil;
    self.backgroundColor = fill;
    _backdrop.hidden = _rim.hidden = _contentView.hidden = _blur.hidden = _solid;
    if (restoring) {
        _meshSize = CGSizeZero;
        [self setNeedsLayout];
    }
}
- (void)setClear:(BOOL)value {
    if (_clear == value) return;
    _clear = value;
    if (_backdrop && !installFilters(_backdrop, _blurRadius, value)) [self useBlur];
}
- (void)setBlurRadius:(CGFloat)value {
    if (_blurRadius == value) return;
    _blurRadius = value;
    if (_backdrop && !_clear && !installFilters(_backdrop, value, NO)) [self useBlur];
}
- (void)setCapsule:(BOOL)value {
    if (_capsule == value) return;
    _capsule = value;
    [self setNeedsLayout];
}
- (void)setCornerRadius:(CGFloat)value {
    if (_cornerRadius == value) return;
    _cornerRadius = value;
    [self setNeedsLayout];
}
- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    CGFloat half = MIN(size.width, size.height) / 2;
    CGFloat radius = _capsule ? half : MIN(_cornerRadius, half);
    if (half <= 0 || (CGSizeEqualToSize(size, _meshSize) && radius == _meshRadius)) return;
    _meshSize = size;
    _meshRadius = radius;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.cornerRadius = radius;
    if (_backdrop && !_solid) {
        _backdrop.frame = self.bounds;
        if (installMesh(_backdrop, size, radius, 24)) SGLegacyLayoutRim(_rim, self.bounds, radius);
        else [self useBlur];
    }
    [CATransaction commit];
}
@end
