#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRSurface.h"

%hook _TtC26Connect_DevicePickerUIImpl26DevicePickerViewController
- (void)viewDidLayoutSubviews {
    %orig;
    SGRSheetSurface((UIViewController *)self);
    Class shape = NSClassFromString(@"_TtC7SwiftUIP33_A34643117F00277B93DEBAB70EC0697122_UIShapeHitTestingView");
    if (!shape) return;
    SGForEachView(((UIViewController *)self).viewIfLoaded, ^(UIView *view) {
        if (![view isMemberOfClass:shape] || view.subviews.count || SGIsVisibleColor(view.layer.backgroundColor)) return;
        CGSize size = view.bounds.size;
        if (size.width >= view.superview.bounds.size.width * 0.9 && size.height >= 8 && size.height <= 80)
            view.layer.opacity = 0;
    });
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    if (!SGBelowiOS26()) return;
    %init;
}
