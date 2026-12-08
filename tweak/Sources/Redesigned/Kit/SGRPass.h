#import <UIKit/UIKit.h>

void SGRPassController(Class cls, void (^pass)(UIViewController *page));
void SGRPassView(Class cls, void (^pass)(UIView *view));

static inline UIView *SGRChildOfClass(UIView *root, Class cls) {
    for (UIView *child in root.subviews) if ([child isKindOfClass:cls]) return child;
    return nil;
}
