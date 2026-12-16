// Private UIKit the SDK does not declare.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

// The first matching method declared on this class, never an inherited method.
static inline Method SGOwnMethod(Class cls, SEL selector) {
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    Method own = NULL;
    for (unsigned int i = 0; i < count && !own; i++) {
        if (method_getName(methods[i]) == selector) own = methods[i];
    }
    free(methods);
    return own;
}

static inline BOOL SGMethodMatches(Method method, const char *result, NSArray<NSString *> *arguments) {
    if (!method || method_getNumberOfArguments(method) != arguments.count + 2) return NO;
    char *type = method_copyReturnType(method);
    BOOL valid = type && !strcmp(type, result);
    free(type);
    for (unsigned i = 0; valid && i < arguments.count + 2; i++) {
        const char *expected = i == 0 ? "@" : i == 1 ? ":" : arguments[i - 2].UTF8String;
        type = method_copyArgumentType(method, i);
        valid = type && !strcmp(type, expected);
        free(type);
    }
    return valid;
}

@interface UIView (SGPrivate)
- (NSString *)recursiveDescription;
@end

@interface UIViewController (SGPrivate)
- (NSString *)_printHierarchy;
@end
