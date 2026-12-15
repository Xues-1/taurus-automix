#import <UIKit/UIKit.h>

void SGSheetMenuUpdate(UITableView *table, NSString *layoutKey);
// NO for the reload that installs our own row order.
BOOL SGSheetMenuWillReload(UITableView *table);
void SGSheetMenuDidDisappear(UITableView *table);
BOOL SGSheetMenuRead(UITableView *table);
