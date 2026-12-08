#import "SGRPass.h"
#import <objc/runtime.h>
#import "Core/SGRuntime.h"

static void afterLayout(Class cls, SEL selector, void (^pass)(id)) {
    Method method = class_getInstanceMethod(cls, selector);
    if (!SGMethodMatches(method, "v", @[])) return;
    Class parent = class_getSuperclass(cls);
    IMP own = method == class_getInstanceMethod(parent, selector) ? NULL : method_getImplementation(method);
    IMP replacement = imp_implementationWithBlock(^(id target) {
        ((void (*)(id, SEL))(own ?: class_getMethodImplementation(parent, selector)))(target, selector);
        pass(target);
    });
    if (own) method_setImplementation(method, replacement);
    else class_addMethod(cls, selector, replacement, method_getTypeEncoding(method));
}

void SGRPassController(Class cls, void (^pass)(UIViewController *)) {
    if ([cls isSubclassOfClass:UIViewController.class])
        afterLayout(cls, @selector(viewDidLayoutSubviews), pass);
}

void SGRPassView(Class cls, void (^pass)(UIView *)) {
    if (![cls isSubclassOfClass:UIView.class]) return;
    afterLayout(cls, @selector(layoutSubviews), pass);
    afterLayout(cls, @selector(didMoveToWindow), pass);
}
