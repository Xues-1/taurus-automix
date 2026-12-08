#import <UIKit/UIKit.h>

BOOL SGGlassTouchEnabled(UIView *pane);
void SGGlassInteractive(UIView *host, UIView *pane);
void SGGlassInteractiveVia(UIView *touched, UIView *host, UIView *pane);
void SGGlassInteractiveGroup(UIView *touched, UIView *host, UIView *pane, NSHashTable<UIView *> *controls);
void SGGlassDetachTouch(UIView *pane);
void SGGlassSyncTouch(UIView *pane);
