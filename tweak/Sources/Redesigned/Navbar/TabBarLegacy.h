#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "Core/SGLegacyGlass.h"

static inline void SGRDarkenLegacyBarGlass(UIView *pane) {
    if (![pane isKindOfClass:SGLegacyGlassView.class]) return;
    UIView *content = ((SGLegacyGlassView *)pane).contentView;
    static char key;
    if (objc_getAssociatedObject(content,&key)) return;
    // Core owns the material tint. Composite black over its grayscale tint, so the transition can copy one color.
    CGFloat white = 0, alpha = 0;
    [content.backgroundColor getWhite:&white alpha:&alpha];
    const CGFloat shade = .63;
    CGFloat tint = alpha*(1-shade);
    content.backgroundColor = [UIColor colorWithWhite:white*tint/(shade+tint) alpha:shade+tint];
    objc_setAssociatedObject(content,&key,@YES,OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static inline void SGRLimitDetachedPresentation(NSMutableArray *main, NSMutableArray *apart) {
    if (apart.count <= 1) return;
    NSRange preceding = NSMakeRange(0,apart.count-1);
    [main addObjectsFromArray:[apart subarrayWithRange:preceding]];
    [apart removeObjectsInRange:preceding];
}

@interface SGRLegacyPlatterView : UIView
- (void)layoutForBar:(UITabBar *)bar;
- (UITabBarItem *)itemAt:(CGPoint)point;
- (void)placeLens:(BOOL)animated;
- (void)prepareRoll:(NSArray<UIView *> *)sources inHost:(UIView *)host;
- (void)rollFrom:(CGRect)previous sources:(NSArray<UIView *> *)sources inHost:(UIView *)host;
- (void)finishRoll;
@end
