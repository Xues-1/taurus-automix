#import "SGAlbumCovers.h"
#import "Core/SGUIMode.h"
#import <objc/runtime.h>
#import <ImageIO/ImageIO.h>

static char kSGSpotifyImageKey24, kOwned, kBinding;
static NSDictionary<NSString *, NSURL *> *snapshot;
static NSHashTable<UIImageView *> *hosts;
static NSCache<NSString *, UIImage *> *decoded;
static NSMutableDictionary<NSString *, NSMutableArray *> *pending;

@interface SGListCoverOverlay : UIImageView <SGAlbumCoverPresentation>
@end
@implementation SGListCoverOverlay
@end

@interface SGCoverBinding : NSObject
@property(nonatomic, copy) NSString *owner, *album, *revision;
@property(nonatomic) NSUInteger generation;
@property(nonatomic) BOOL explicitHost;
@property(nonatomic, strong) UIImageView *overlay;
@property(nonatomic, copy) void (^changed)(UIImage *);
@end
@implementation SGCoverBinding
@end

BOOL SGAlbumCoverShowsSelection(UIImageView *host, NSString *owner, NSString *album) {
    SGCoverBinding *binding = objc_getAssociatedObject(host, &kBinding);
    return host && binding.explicitHost && [binding.owner isEqual:owner] && [binding.album isEqual:album] &&
        binding.revision && binding.overlay.image && binding.overlay.superview == host;
}

NSString *SGAlbumCoverDigest(UIImage *image) {
    return objc_getAssociatedObject(image, &kSGSpotifyImageKey24);
}
static void tag(UIImage *image, NSString *key) {
    if (key && ![key isEqual:SGAlbumCoverDigest(image)])
        objc_setAssociatedObject(image, &kSGSpotifyImageKey24, key, OBJC_ASSOCIATION_COPY);
}
void SGAlbumCoverMarkOwnedImageView(UIImageView *view) {
    objc_setAssociatedObject(view, &kOwned, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static void pixels(NSURL *url, void (^ready)(UIImage *)) {
    NSString *revision = url.lastPathComponent;
    UIImage *cached = [decoded objectForKey:revision];
    if (cached) { ready(cached); return; }
    if (pending[revision]) { [pending[revision] addObject:[ready copy]]; return; }
    pending[revision] = [NSMutableArray arrayWithObject:[ready copy]];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
        NSDictionary *options = @{(id)kCGImageSourceShouldCacheImmediately:@YES};
        CGImageRef cg = src ? CGImageSourceCreateImageAtIndex(src, 0, (__bridge CFDictionaryRef)options) : NULL;
        UIImage *image = cg ? [UIImage imageWithCGImage:cg] : nil;
        NSUInteger bytes = cg ? CGImageGetBytesPerRow(cg) * CGImageGetHeight(cg) : 0;
        if (cg) CGImageRelease(cg);
        if (src) CFRelease(src);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (image) [decoded setObject:image forKey:revision cost:bytes];
            NSArray *replies = pending[revision];
            [pending removeObjectForKey:revision];
            for (void (^reply)(UIImage *) in replies) reply(image);
        });
    });
}
static SGCoverBinding *bindingFor(UIImageView *host) {
    SGCoverBinding *binding = objc_getAssociatedObject(host, &kBinding);
    if (!binding) {
        binding = [SGCoverBinding new];
        objc_setAssociatedObject(host, &kBinding, binding, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return binding;
}
static void withdraw(SGCoverBinding *binding) {
    binding.generation++;
    binding.revision = nil;
    if (!binding.overlay) return;
    [binding.overlay removeFromSuperview];
    binding.overlay = nil;
    if (binding.changed) binding.changed(nil);
}
static void placeOverlay(UIImageView *host, SGCoverBinding *binding) {
    UIImageView *overlay = binding.overlay;
    if (!overlay) return;
    CGRect bounds = host.bounds, draw = bounds;
    CGSize size = host.image.size;
    if (!binding.explicitHost && size.width > 0 && size.height > 0 && !CGRectIsEmpty(bounds)) {
        UIViewContentMode mode = host.contentMode;
        if (mode == UIViewContentModeScaleAspectFit || mode == UIViewContentModeScaleAspectFill) {
            CGFloat x = bounds.size.width / size.width, y = bounds.size.height / size.height;
            CGFloat scale = mode == UIViewContentModeScaleAspectFit ? MIN(x,y) : MAX(x,y);
            size = CGSizeMake(size.width * scale, size.height * scale);
        } else if (mode == UIViewContentModeScaleToFill || mode == UIViewContentModeRedraw) size = bounds.size;
        draw = CGRectMake(CGRectGetMidX(bounds) - size.width / 2, CGRectGetMidY(bounds) - size.height / 2, size.width, size.height);
        if (mode == UIViewContentModeLeft || mode == UIViewContentModeTopLeft || mode == UIViewContentModeBottomLeft) draw.origin.x = CGRectGetMinX(bounds);
        if (mode == UIViewContentModeRight || mode == UIViewContentModeTopRight || mode == UIViewContentModeBottomRight) draw.origin.x = CGRectGetMaxX(bounds) - size.width;
        if (mode == UIViewContentModeTop || mode == UIViewContentModeTopLeft || mode == UIViewContentModeTopRight) draw.origin.y = CGRectGetMinY(bounds);
        if (mode == UIViewContentModeBottom || mode == UIViewContentModeBottomLeft || mode == UIViewContentModeBottomRight) draw.origin.y = CGRectGetMaxY(bounds) - size.height;
    }
    CGRect visible = CGRectIsEmpty(bounds) ? bounds : CGRectIntersection(bounds, draw);
    if (!CGRectEqualToRect(overlay.frame, visible)) overlay.frame = visible;
    if (!binding.explicitHost && !CGRectIsEmpty(draw)) {
        CGRect crop = CGRectMake((visible.origin.x - draw.origin.x) / draw.size.width, (visible.origin.y - draw.origin.y) / draw.size.height,
                                 visible.size.width / draw.size.width, visible.size.height / draw.size.height);
        if (!CGRectEqualToRect(overlay.layer.contentsRect, crop)) overlay.layer.contentsRect = crop;
    }
}
static void refresh(UIImageView *host) {
    SGCoverBinding *binding = objc_getAssociatedObject(host, &kBinding);
    NSString *key = SGAlbumCoverDigest(host.image);
    if (!binding.explicitHost && objc_getAssociatedObject(host, &kOwned)) return;
    CGSize size = host.image.size;
    BOOL candidate = key && size.height > 0 && size.width / size.height >= 0.95 && size.width / size.height <= 1.05;
    if (!host.window && binding.owner && binding.changed) {
        [hosts addObject:host];
        [binding.overlay removeFromSuperview];
        if (binding.revision && (!binding.overlay || ![binding.revision isEqual:SGAlbumCoverStillToken(binding.album)])) withdraw(binding);
        return;
    }
    if (!host.window || !(binding.explicitHost ? binding.owner != nil : candidate)) {
        if (binding.revision) withdraw(binding);
        [hosts removeObject:host];
        return;
    }
    if (!binding) binding = bindingFor(host);
    [hosts addObject:host];
    NSURL *file = binding.explicitHost ? SGAlbumCoverStillURL(binding.album) : snapshot[key];
    NSString *revision = file.lastPathComponent;
    if (binding.revision == revision || [revision isEqual:binding.revision]) {
        if (binding.overlay && binding.overlay.superview != host) {
            [host addSubview:binding.overlay];
            [NSNotificationCenter.defaultCenter postNotificationName:SGAlbumCoverPosterDidAppear object:host];
        }
        placeOverlay(host, binding);
        return;
    }
    withdraw(binding);
    binding.revision = revision;
    if (!file) return;
    NSUInteger generation = binding.generation;
    __weak UIImageView *weakHost = host;
    pixels(file, ^(UIImage *image) {
        UIImageView *target = weakHost;
        if (!target.window || binding.generation != generation || ![binding.revision isEqual:revision]) return;
        if (!image) { binding.revision = nil; return; }
        UIImageView *overlay = [[SGListCoverOverlay alloc] initWithFrame:target.bounds];
        SGAlbumCoverMarkOwnedImageView(overlay);
        overlay.contentMode = binding.explicitHost ? UIViewContentModeScaleAspectFill : UIViewContentModeScaleToFill;
        overlay.clipsToBounds = YES;
        overlay.userInteractionEnabled = NO;
        overlay.accessibilityElementsHidden = YES;
        overlay.image = image;
        binding.overlay = overlay;
        [target addSubview:overlay];
        placeOverlay(target, binding);
        [NSNotificationCenter.defaultCenter postNotificationName:SGAlbumCoverPosterDidAppear object:target];
        if (binding.changed) binding.changed(image);
    });
}
void SGAlbumCoverBindHost(UIImageView *host, NSString *owner, NSString *album) {
    if (!host || !SGRedesignedUI()) return;
    SGCoverBinding *binding = bindingFor(host);
    if (!binding.explicitHost || !(owner == binding.owner || [owner isEqual:binding.owner]) ||
        !(album == binding.album || [album isEqual:binding.album])) withdraw(binding);
    binding.explicitHost = YES;
    binding.owner = owner;
    binding.album = album;
    refresh(host);
}
void SGAlbumCoverObserveOverlay(UIImageView *view, void (^changed)(UIImage *)) {
    if (!view || !SGRedesignedUI()) return;
    bindingFor(view).changed = changed;
}
static void refreshHosts(void) {
    for (UIImageView *host in hosts.allObjects) refresh(host);
}
void SGListCoverPublish(NSDictionary<NSString *, NSURL *> *byKey) {
    if (!SGRedesignedUI()) return;
    snapshot = byKey;
    refreshHosts();
}

@interface SPTImageLoaderImplementation : NSObject
@property (nonatomic, readonly) id delegate;
@end
%hook SPTImageLoaderImplementation
- (void)dispatchSuccessCallbackWithImage:(UIImage *)original forURL:(NSURL *)url startTime:(id)start context:(id)context {
    NSString *key = SGAlbumCoverImageKey(url);
    if (original && key) {
        id delegate = self.delegate;
        if (![delegate isKindOfClass:NSClassFromString(@"SPTImageLoaderPersistentOperation")] &&
            ![delegate isKindOfClass:NSClassFromString(@"SPTSpotlightItemsImageLoader")] &&
            ![delegate isKindOfClass:NSClassFromString(@"SPTBMWLoggedInSession")]) {
            tag(original, key);
            SGAlbumCoverListRequested();
        }
    }
    %orig;
}
%end

%hook UIImageView
- (void)setImage:(UIImage *)image {
    %orig;
    if (SGAlbumCoverDigest(image) || objc_getAssociatedObject(self, &kBinding)) {
        if (NSThread.isMainThread) refresh(self);
        else dispatch_async(dispatch_get_main_queue(), ^{ refresh(self); });
    }
}
- (void)didMoveToWindow {
    %orig;
    if (NSThread.isMainThread && (objc_getAssociatedObject(self, &kBinding) || SGAlbumCoverDigest(self.image))) refresh(self);
}
- (void)layoutSubviews {
    %orig;
    SGCoverBinding *binding = objc_getAssociatedObject(self, &kBinding);
    placeOverlay(self, binding);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    hosts = [NSHashTable weakObjectsHashTable];
    decoded = [NSCache new]; decoded.totalCostLimit = 32 * 1024 * 1024;
    pending = [NSMutableDictionary dictionary];
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:UISceneDidActivateNotification object:nil queue:nil
        usingBlock:^(NSNotification *note) { dispatch_async(dispatch_get_main_queue(), ^{ refreshHosts(); }); }];
}
