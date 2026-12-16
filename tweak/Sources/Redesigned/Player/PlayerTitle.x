// Apple Music title row for the redesigned player:
// - Simplifies titles when SGKeyLyricsSimplifyTitles is enabled (SGLyricsSimplifiedTitle).
// - Applies Apple Music typography (20pt semibold title / 20pt regular artist, 17/15 while Lyrics or Queue is open)
//   and backdrop-reactive artist ink (plusL / SGRInkFor).
// - Hides Spotify's badge-stack explicit holders so the artist aligns flush under the title, and draws the crisp
//   inline [E] / [19] symbol immediately after the title text, centered on cap height.
// Never touches PlayerMenu.x, PlayerMixing.x, DJPlayer.x, or SGRGlyph.m.
#import <objc/runtime.h>
#import <objc/message.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/Player/PlayerState.h"
#import "Player.h"

static char kOriginalKey, kRoleKey, kWantsHiddenKey, kMarkKey;
static NSString *const kExplicitID = @"Components.UI.ExplicitIcon";
static NSString *const kAgeID = @"Components.UI.19andOverIcon";
static NSString *const kLabelPrefix = @"SGRShownTitle_";
static NSString *const kHolderPrefix = @"SGRHeldMark_";
static NSString *const kContainerPrefix = @"SGRTitleRow_";

static const CGFloat kTitleSize = 20, kArtistSize = 20;
static const CGFloat kTitlePageSize = 17, kArtistPageSize = 15;
static const CGFloat kMarkSidePerCapHeight = 1.1, kMarkGapPerSide = 0.5;
static const CGFloat kArtistInk = 0.48, kArtistInkLight = 0.9;

@interface SGRTitleMark : UIImageView
@end
@implementation SGRTitleMark
@end

static NSMutableDictionary<NSString *, NSValue *> *sg_setters;
static BOOL sg_simplify, sg_placeQueued, sg_placing;
static __weak UILabel *sg_titleLabel, *sg_artistLabel;
static __weak UIView *sg_titleView, *sg_artistView;

static void placeSoon(void);
static void placeRow(void);

static NSString *setterKey(Class cls, SEL selector) {
    return [NSString stringWithFormat:@"%@:%@", NSStringFromClass(cls), NSStringFromSelector(selector)];
}

static IMP spotifys(id view, SEL selector) {
    for (Class cls = object_getClass(view); cls; cls = class_getSuperclass(cls)) {
        NSValue *entry = sg_setters[setterKey(cls, selector)];
        if (entry) return (IMP)entry.pointerValue;
    }
    return NULL;
}

static BOOL isTitle(UILabel *label) {
    return [objc_getAssociatedObject(label, &kRoleKey) boolValue];
}

static UIFont *shownFont(BOOL title, UIFont *given) {
    BOOL pageOpen = SGRPlayerPageOpen();
    CGFloat size = title ? (pageOpen ? kTitlePageSize : kTitleSize) : (pageOpen ? kArtistPageSize : kArtistSize);
    UIFontWeight weight = title ? UIFontWeightSemibold : UIFontWeightRegular;
    UIFontDescriptor *desc = given.fontDescriptor;
    if (desc && [desc.fontAttributes[UIFontDescriptorNameAttribute] isKindOfClass:NSString.class]) {
        return [UIFont systemFontOfSize:size weight:weight];
    }
    return [UIFont systemFontOfSize:size weight:weight];
}

static NSString *shownFor(BOOL title, NSString *text) {
    if (!title || !sg_simplify || !text.length) return nil;
    SPTPlayerTrack *track = SGPlayerState().track;
    if (track && ![text isEqualToString:track.trackTitle]) return nil;
    NSString *out = SGLyricsSimplifiedTitle(text);
    return out.length && ![out isEqualToString:text] ? out : nil;
}

static void setShownText(UILabel *self, SEL _cmd, NSString *text) {
    NSString *shown = shownFor(isTitle(self), text);
    objc_setAssociatedObject(self, &kOriginalKey, text, OBJC_ASSOCIATION_COPY_NONATOMIC);
    IMP orig = spotifys(self, _cmd);
    if (orig) ((void (*)(id, SEL, NSString *))orig)(self, _cmd, shown ?: text);
    if (isTitle(self)) placeSoon();
}

static void setShownAttributedText(UILabel *self, SEL _cmd, NSAttributedString *text) {
    BOOL title = isTitle(self);
    NSString *shown = shownFor(title, text.string);
    objc_setAssociatedObject(self, &kOriginalKey, text.string, OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSDictionary *attributes = text.length ? [text attributesAtIndex:0 effectiveRange:NULL] : @{};
    NSAttributedString *drawn = shown ? [[NSAttributedString alloc] initWithString:shown attributes:attributes] : text;
    IMP orig = spotifys(self, _cmd);
    if (orig) ((void (*)(id, SEL, NSAttributedString *))orig)(self, _cmd, drawn);
    SEL fontSel = @selector(setFont:), colorSel = @selector(setTextColor:);
    UIFont *given = [attributes[NSFontAttributeName] isKindOfClass:UIFont.class] ? attributes[NSFontAttributeName] : self.font;
    IMP fontOrig = spotifys(self, fontSel);
    if (fontOrig) ((void (*)(id, SEL, UIFont *))fontOrig)(self, fontSel, shownFont(title, given));
    if (!title) {
        BOOL contrast = UIAccessibilityDarkerSystemColorsEnabled(), plusL = YES;
        UIColor *ink = contrast ? SGRSecondary() : SGRInkFor(self, kArtistInk, kArtistInkLight, &plusL);
        IMP colorOrig = spotifys(self, colorSel);
        if (colorOrig) ((void (*)(id, SEL, UIColor *))colorOrig)(self, colorSel, ink);
        NSString *filter = contrast || !plusL ? nil : @"plusL";
        if (![self.layer.compositingFilter isEqual:filter]) self.layer.compositingFilter = filter;
    }
    if (title) placeSoon();
}

static void setShownFont(UILabel *self, SEL _cmd, UIFont *font) {
    IMP orig = spotifys(self, _cmd);
    if (orig) ((void (*)(id, SEL, UIFont *))orig)(self, _cmd, shownFont(isTitle(self), font));
}

static void setShownColor(UILabel *self, SEL _cmd, UIColor *color) {
    BOOL title = isTitle(self), contrast = UIAccessibilityDarkerSystemColorsEnabled(), plusL = YES;
    UIColor *ink = title ? (color ?: SGRPrimary()) : (contrast ? SGRSecondary() : SGRInkFor(self, kArtistInk, kArtistInkLight, &plusL));
    IMP orig = spotifys(self, _cmd);
    if (orig) ((void (*)(id, SEL, UIColor *))orig)(self, _cmd, ink);
    if (!title) {
        NSString *filter = contrast || !plusL ? nil : @"plusL";
        if (![self.layer.compositingFilter isEqual:filter]) self.layer.compositingFilter = filter;
    }
}

static BOOL wantsHidden(UIView *holder) {
    NSNumber *wish = objc_getAssociatedObject(holder, &kWantsHiddenKey);
    return wish ? wish.boolValue : holder.hidden;
}

static void setHeldHidden(UIView *self, SEL _cmd, BOOL hidden) {
    IMP orig = spotifys(self, _cmd);
    if (!objc_getAssociatedObject(self, &kWantsHiddenKey)) {
        if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, hidden);
        return;
    }
    BOOL changed = wantsHidden(self) != hidden;
    objc_setAssociatedObject(self, &kWantsHiddenKey, @(hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    if (orig) ((void (*)(id, SEL, BOOL))orig)(self, _cmd, YES);
    if (changed) placeSoon();
}

static void layoutTitleContainer(UIView *self, SEL _cmd) {
    IMP orig = spotifys(self, _cmd);
    if (orig) ((void (*)(id, SEL))orig)(self, _cmd);
    placeRow();
}

typedef struct { SEL selector; IMP ours; } SGROverride;

static Class subclassOf(Class original, NSString *prefix, const SGROverride *overrides, size_t count) {
    NSString *name = [prefix stringByAppendingString:NSStringFromClass(original)];
    Class made = NSClassFromString(name);
    if (made) return made;
    made = objc_allocateClassPair(original, name.UTF8String, 0);
    if (!made) return nil;
    if (!sg_setters) sg_setters = [NSMutableDictionary dictionary];
    for (size_t i = 0; i < count; i++) {
        Method method = class_getInstanceMethod(original, overrides[i].selector);
        if (!method) continue;
        sg_setters[setterKey(made, overrides[i].selector)] = [NSValue valueWithPointer:(void *)method_getImplementation(method)];
        class_addMethod(made, overrides[i].selector, overrides[i].ours, method_getTypeEncoding(method));
    }
    Class (^asked)(id) = ^Class(id me) { return original; };
    class_addMethod(made, @selector(class), imp_implementationWithBlock(asked), "#@:");
    objc_registerClassPair(made);
    return made;
}

static BOOL madeUnder(UIView *view, NSString *prefix) {
    for (Class cls = object_getClass(view); cls; cls = class_getSuperclass(cls)) {
        if ([NSStringFromClass(cls) hasPrefix:prefix]) return YES;
    }
    return NO;
}

static void adopt(UILabel *label, BOOL title) {
    if (![label isKindOfClass:UILabel.class]) return;
    if (!madeUnder(label, kLabelPrefix)) {
        SGROverride setters[] = {
            {@selector(setText:), (IMP)setShownText},
            {@selector(setAttributedText:), (IMP)setShownAttributedText},
            {@selector(setFont:), (IMP)setShownFont},
            {@selector(setTextColor:), (IMP)setShownColor},
        };
        Class shown = subclassOf(object_getClass(label), kLabelPrefix, setters, sizeof(setters) / sizeof(*setters));
        if (!shown) return;
        objc_setAssociatedObject(label, &kOriginalKey, label.text, OBJC_ASSOCIATION_COPY_NONATOMIC);
        object_setClass(label, shown);
    }
    objc_setAssociatedObject(label, &kRoleKey, @(title), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [label setText:objc_getAssociatedObject(label, &kOriginalKey)];
    [label setFont:label.font];
    [label setTextColor:label.textColor];
    if (!title) {
        __weak UILabel *weak = label;
        SGRBackdropInkObserve(label, ^{ [weak setTextColor:weak.textColor]; });
    }
}

static UILabel *drawingLabel(UIView *view) {
    if ([view isKindOfClass:UILabel.class]) return (UILabel *)view;
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:UILabel.class]) return (UILabel *)sub;
    }
    return nil;
}

static CGRect untransformed(UIView *view) {
    CGSize size = view.bounds.size;
    return CGRectMake(view.center.x - size.width / 2, view.center.y - size.height / 2, size.width, size.height);
}

static UIView *spotifyMark(UIView *root, NSString *identifier) {
    if ([root isKindOfClass:SGRTitleMark.class]) return nil;
    if ([root.accessibilityIdentifier isEqualToString:identifier]) return root;
    for (UIView *sub in root.subviews) {
        UIView *found = spotifyMark(sub, identifier);
        if (found) return found;
    }
    return nil;
}

static UIView *arrangedHolder(UIView *view, UIView *root) {
    for (UIView *v = view; v && v != root; v = v.superview) {
        if ([v.superview isKindOfClass:UIStackView.class] && [((UIStackView *)v.superview).arrangedSubviews containsObject:v]) return v;
    }
    return nil;
}

@interface SGRMarkVisibility : NSObject
@property (nonatomic, strong) CALayer *layer;
@end
@implementation SGRMarkVisibility {
    NSArray<NSString *> *_observedKeys;
}
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != &_layer) { [super observeValueForKeyPath:path ofObject:object change:change context:context]; return; }
    if ([path isEqual:@"bounds"] && CGRectIsEmpty([change[NSKeyValueChangeOldKey] CGRectValue]) ==
                                    CGRectIsEmpty([change[NSKeyValueChangeNewKey] CGRectValue])) return;
    if (NSThread.isMainThread) placeSoon();
    else dispatch_async(dispatch_get_main_queue(), ^{ placeSoon(); });
}
- (void)dealloc {
    for (NSString *key in _observedKeys) [_layer removeObserver:self forKeyPath:key context:&_layer];
}
- (instancetype)initWithView:(UIView *)view holder:(BOOL)holder {
    if ((self = [super init])) {
        _layer = view.layer;
        _observedKeys = holder ? @[@"opacity", @"bounds"] : @[@"hidden", @"opacity", @"bounds"];
        for (NSString *key in _observedKeys) {
            [_layer addObserver:self forKeyPath:key options:NSKeyValueObservingOptionOld | NSKeyValueObservingOptionNew context:&_layer];
        }
    }
    return self;
}
@end

static void watchMarkVisibility(UIView *view, BOOL holder) {
    static char key;
    if (!objc_getAssociatedObject(view, &key)) {
        objc_setAssociatedObject(view, &key, [[SGRMarkVisibility alloc] initWithView:view holder:holder], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static BOOL markIsShown(UIView *source, UIView *holder) {
    if (wantsHidden(holder) || holder.alpha <= 0.01) return NO;
    UIView *ink = drawingLabel(source) ?: source;
    for (UIView *v = ink; v; v = v.superview) {
        if (v != holder && (v.hidden || v.alpha <= 0.01)) return NO;
        if ((v == ink || v == source) && CGRectIsEmpty(v.bounds)) return NO;
        if (v == holder) return YES;
    }
    return NO;
}

static UIImage *markGlyph(NSString *text) {
    if (!text.length) return nil;
    BOOL number = [text rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet.invertedSet].location == NSNotFound;
    NSString *name = [NSString stringWithFormat:number ? @"%@.circle.fill" : @"%@.square.fill", text.lowercaseString];
    return [UIImage systemImageNamed:name];
}

static CGFloat markSide(UIFont *font) {
    return font.capHeight * kMarkSidePerCapHeight;
}

static CGFloat baselineOffset(UILabel *label) {
    if (!label.attributedText.length) return label.font.ascender;
    NSTextStorage *storage = [[NSTextStorage alloc] initWithAttributedString:label.attributedText];
    NSLayoutManager *layout = [NSLayoutManager new];
    NSTextContainer *box = [[NSTextContainer alloc] initWithSize:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)];
    box.lineFragmentPadding = 0;
    [layout addTextContainer:box];
    [storage addLayoutManager:layout];
    if (!layout.numberOfGlyphs) return label.font.ascender;
    CGRect line = [layout lineFragmentUsedRectForGlyphAtIndex:0 effectiveRange:NULL];
    return (label.bounds.size.height - line.size.height) / 2 + [layout locationForGlyphAtIndex:0].y;
}

static void placeMark(SGRTitleMark *mark, UIView *titleView, UILabel *title) {
    UIView *container = mark.superview;
    [container layoutIfNeeded];
    BOOL rtl = container.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGRect box = untransformed(titleView);
    CGRect label = title == titleView ? box : [title.superview convertRect:title.frame toView:container];
    UIFont *font = title.font;
    CGFloat side = markSide(font), gap = side * kMarkGapPerSide, text = title.intrinsicContentSize.width;
    BOOL longer = text > box.size.width + 0.5;
    CGFloat maxEnd = rtl ? CGRectGetMinX(container.bounds) + side : CGRectGetMaxX(container.bounds) - gap - side;
    CGFloat rawEnd = rtl ? (longer ? CGRectGetMinX(box) : MAX(CGRectGetMinX(box), CGRectGetMaxX(label) - text))
                         : (longer ? CGRectGetMaxX(box) : MIN(CGRectGetMaxX(box), CGRectGetMinX(label) + text));
    CGFloat x = rtl ? MAX(maxEnd, rawEnd - gap - side) : MIN(maxEnd, rawEnd + gap);
    CGFloat baseline = CGRectGetMinY(label) + baselineOffset(title);
    CGRect frame = CGRectMake(x, baseline - font.capHeight / 2 - side / 2, side, side);
    if (!CGRectEqualToRect(mark.frame, frame)) mark.frame = frame;
    UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithPointSize:side];
    if (![mark.preferredSymbolConfiguration isEqual:size]) mark.preferredSymbolConfiguration = size;
    if (![mark.tintColor isEqual:SGRSecondary()]) mark.tintColor = SGRSecondary();
}

static void placeRowNow(void) {
    UIView *titleView = sg_titleView, *artistView = sg_artistView;
    UILabel *title = sg_titleLabel;
    UIView *container = titleView.superview;
    if (!title || !container) return;
    if (!madeUnder(container, kContainerPrefix)) {
        SGROverride laying[] = {{@selector(layoutSubviews), (IMP)layoutTitleContainer}};
        Class watched = subclassOf(object_getClass(container), kContainerPrefix, laying, 1);
        if (watched) object_setClass(container, watched);
    }
    NSMutableArray<UIView *> *holders = [NSMutableArray array];
    UIView *shown = nil;
    SGRExplicitBadgeStyle style = SGRExplicitBadgeStyleNow();
    UIImage *glyph = nil;
    for (NSString *identifier in @[kAgeID, kExplicitID]) {
        UIView *spotify = spotifyMark(container, identifier);
        UIView *holder = arrangedHolder(spotify, container);
        if (!holder) continue;
        UILabel *label = drawingLabel(spotify);
        watchMarkVisibility(holder, YES);
        if (spotify != holder) watchMarkVisibility(spotify, NO);
        if (label && label != spotify) watchMarkVisibility(label, NO);
        UIImage *drawn = style == SGRExplicitBadgeSpotify ? markGlyph(label.text) : nil;
        if (style == SGRExplicitBadgeSpotify && !drawn) {
            NSNumber *wish = objc_getAssociatedObject(holder, &kWantsHiddenKey);
            if (wish) {
                objc_setAssociatedObject(holder, &kWantsHiddenKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                holder.hidden = wish.boolValue;
            }
            continue;
        }
        if (!madeUnder(holder, kHolderPrefix)) {
            SGROverride hiding[] = {{@selector(setHidden:), (IMP)setHeldHidden}};
            Class held = subclassOf(object_getClass(holder), kHolderPrefix, hiding, 1);
            if (!held) continue;
            object_setClass(holder, held);
        }
        if (!objc_getAssociatedObject(holder, &kWantsHiddenKey)) {
            BOOL wish = holder.hidden;
            objc_setAssociatedObject(holder, &kWantsHiddenKey, @(wish), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            holder.hidden = wish;
        }
        [holders addObject:holder];
        if (!shown && markIsShown(spotify, holder)) {
            shown = spotify;
            glyph = drawn;
        }
    }
    SGRTitleMark *mark = objc_getAssociatedObject(container, &kMarkKey);
    if (!mark && shown) {
        mark = [SGRTitleMark new];
        mark.contentMode = UIViewContentModeScaleAspectFit;
        objc_setAssociatedObject(container, &kMarkKey, mark, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (mark && mark.superview != container) [container insertSubview:mark aboveSubview:titleView];
    if (mark.hidden != !shown) mark.hidden = !shown;
    if (shown) {
        if (style == SGRExplicitBadgeE || style == SGRExplicitBadge19) {
            glyph = SGRExplicitBadgeImage(style, markSide(title.font), nil);
        }
        if (![mark.image isEqual:glyph]) mark.image = glyph;
        mark.isAccessibilityElement = shown.isAccessibilityElement;
        mark.accessibilityLabel = shown.accessibilityLabel;
        mark.accessibilityTraits = shown.accessibilityTraits;
    }
    UIStackView *badges = (UIStackView *)holders.firstObject.superview;
    if (badges && artistView.superview == container) {
        BOOL others = NO;
        for (UIView *badge in badges.arrangedSubviews) others |= !badge.hidden && badge.alpha > 0.01;
        BOOL rtl = container.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
        CGRect from = untransformed(artistView), to = untransformed(titleView);
        CGFloat dx = others ? 0 : (rtl ? CGRectGetMaxX(to) - CGRectGetMaxX(from) : CGRectGetMinX(to) - CGRectGetMinX(from));
        CGAffineTransform move = CGAffineTransformMakeTranslation(dx, 0);
        if (!CGAffineTransformEqualToTransform(artistView.transform, move)) artistView.transform = move;
    }
    if (shown) placeMark(mark, titleView, title);
}

static void placeRow(void) {
    if (sg_placing) return;
    sg_placing = YES;
    placeRowNow();
    sg_placing = NO;
}

static void placeSoon(void) {
    if (sg_placeQueued) return;
    sg_placeQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        sg_placeQueued = NO;
        placeRow();
    });
}

static void restyle(void) {
    for (UILabel *label in @[sg_titleLabel ?: (id)NSNull.null, sg_artistLabel ?: (id)NSNull.null]) {
        if ([label isKindOfClass:UILabel.class] && ![label.font isEqual:shownFont(isTitle(label), label.font)]) {
            [label setFont:label.font];
        }
    }
    placeRow();
}

static void watchTitleView(UIView *view) {
    NSString *identifier = view.accessibilityIdentifier;
    BOOL title = [identifier isEqualToString:@"now-playing-title-label"];
    BOOL artist = [identifier isEqualToString:@"now-playing-subtitle-label"];
    if (!title && !artist) return;
    UILabel *label = drawingLabel(view);
    if (!label) return;
    if (title) {
        sg_titleView = view;
        sg_titleLabel = label;
    } else {
        sg_artistView = view;
        sg_artistLabel = label;
    }
    adopt(label, title);
    placeSoon();
}

%hook UIView
- (void)didMoveToWindow {
    %orig;
    if (!self.window) return;
    if (self.accessibilityIdentifier.length) watchTitleView(self);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    sg_simplify = SGFlag(SGKeyLyricsSimplifyTitles, NO);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:SGSimplifyTitlesDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        sg_simplify = SGFlag(SGKeyLyricsSimplifyTitles, NO);
        UILabel *label = sg_titleLabel;
        if (label) {
            NSString *raw = objc_getAssociatedObject(label, &kOriginalKey) ?: label.text;
            [label setText:raw];
        }
    }];
    [center addObserverForName:SGRPlayerVisibilityDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        restyle();
    }];
    [center addObserverForName:SGRExplicitBadgeDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        placeSoon();
    }];
    %init;
}
