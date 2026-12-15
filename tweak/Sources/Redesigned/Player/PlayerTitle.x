// Simplify Sing / Now Playing titles (SGKeyLyricsSimplifyTitles) via safe per-instance dynamic subclassing.
// Never touches PlayerMenu.x, DJPlayer.x, or 816e7d9 fixes.
#import <objc/runtime.h>
#import <objc/message.h>
#import "Core/SGCore.h"
#import "Shared/Lyrics/Lyrics.h"

static char kOriginalTitleKey, kOrigSetterKey;
static BOOL sg_simplifyTitles = NO;
static __weak UILabel *sg_activeTitleLabel = nil;
static NSMutableDictionary<NSString *, NSValue *> *sg_titleSetters;

static UILabel *innerLabel(UIView *view) {
    if ([view isKindOfClass:UILabel.class]) return (UILabel *)view;
    return (UILabel *)SGFirstView(view, ^BOOL(UIView *v) { return [v isKindOfClass:UILabel.class]; });
}

static void applySimplifiedText(UILabel *label, NSString *raw) {
    if (!label) return;
    objc_setAssociatedObject(label, &kOriginalTitleKey, raw, OBJC_ASSOCIATION_COPY_NONATOMIC);
    NSString *shown = (sg_simplifyTitles && raw.length) ? SGLyricsSimplifiedTitle(raw) : raw;
    NSString *clsName = NSStringFromClass(object_getClass(label));
    IMP origIMP = sg_titleSetters[clsName].pointerValue;
    if (origIMP) ((void (*)(id, SEL, NSString *))origIMP)(label, @selector(setText:), shown);
}

static void sg_setText(id self, SEL _cmd, NSString *text) {
    applySimplifiedText((UILabel *)self, text);
}

static void subclassTitleLabel(UILabel *label) {
    if (!label) return;
    sg_activeTitleLabel = label;
    Class cls = object_getClass(label);
    NSString *clsName = NSStringFromClass(cls);
    if ([clsName hasPrefix:@"SGRTitleSimp_"]) return;
    NSString *subName = [@"SGRTitleSimp_" stringByAppendingString:clsName];
    Class sub = objc_getClass(subName.UTF8String);
    if (!sub) {
        sub = objc_allocateClassPair(cls, subName.UTF8String, 0);
        if (!sub) return;
        Method m = class_getInstanceMethod(cls, @selector(setText:));
        if (m) {
            if (!sg_titleSetters) sg_titleSetters = [NSMutableDictionary dictionary];
            sg_titleSetters[subName] = [NSValue valueWithPointer:(void *)method_getImplementation(m)];
            class_addMethod(sub, @selector(setText:), (IMP)sg_setText, method_getTypeEncoding(m));
        }
        objc_registerClassPair(sub);
    }
    object_setClass(label, sub);
    if (label.text.length && !objc_getAssociatedObject(label, &kOriginalTitleKey)) {
        applySimplifiedText(label, label.text);
    }
}

%hook UILabel
- (void)didMoveToWindow {
    %orig;
    if (!self.window) return;
    for (UIView *v = self; v; v = v.superview) {
        if ([v.accessibilityIdentifier isEqualToString:@"now-playing-title-label"]) {
            subclassTitleLabel(self);
            break;
        }
    }
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    sg_simplifyTitles = SGFlag(SGKeyLyricsSimplifyTitles, NO);
    [NSNotificationCenter.defaultCenter addObserverForName:SGSimplifyTitlesDidChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
        sg_simplifyTitles = SGFlag(SGKeyLyricsSimplifyTitles, NO);
        UILabel *label = sg_activeTitleLabel;
        if (label) {
            NSString *raw = objc_getAssociatedObject(label, &kOriginalTitleKey) ?: label.text;
            applySimplifiedText(label, raw);
        }
    }];
    %init;
}
