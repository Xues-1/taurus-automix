#import <objc/runtime.h>
#import "SheetMenu.h"
#import "MenuLayout.h"
#import "SGRContextMenuRows.h"

// 9.2.2's TableBinder supplies priority and list actions around a separate, optional
// signalling row. The action lives on the control produced for the original path.
enum { Priority, Signalling, List, SectionCount };
@interface SGSheetMenu : NSObject
@property (nonatomic, weak) id binder;
@property (nonatomic, copy) NSArray<NSArray<NSIndexPath *> *> *paths;
@property (nonatomic) BOOL installing;
@end
@implementation SGSheetMenu
@end

static char kMenu;

BOOL SGSheetMenuRead(UITableView *table) {
    SGSheetMenu *menu = objc_getAssociatedObject(table, &kMenu);
    return menu && menu.binder == table.dataSource;
}

BOOL SGSheetMenuWillReload(UITableView *table) {
    SGSheetMenu *menu = objc_getAssociatedObject(table, &kMenu);
    if (menu.installing) return NO;
    if (menu) objc_setAssociatedObject(table, &kMenu, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

void SGSheetMenuDidDisappear(UITableView *table) {
    SGSheetMenu *menu = objc_getAssociatedObject(table, &kMenu);
    if (!menu) return;
    objc_setAssociatedObject(table, &kMenu, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    // UIKit also caches the filtered section counts and cells across presentations.
    if (menu.paths && menu.binder == table.dataSource) [table reloadData];
}

static NSArray *orderedPaths(NSString *layoutKey, NSArray<NSDictionary *> *items, NSArray<NSIndexPath *> *paths) {
    SGRRecordMenuRows(layoutKey, @[items]);
    SGRMenuLayout *layout = SGRMenuLayoutForKey(layoutKey);
    if (SGRMenuLayoutIsDefault(layoutKey, layout)) return nil;
    NSCountedSet *ids = SGRStoredMenuIdentifiers(layoutKey, @[items], nil);
    NSMutableDictionary *slots = [NSMutableDictionary dictionary];
    NSMutableArray *others = [NSMutableArray array];
    for (NSUInteger i = 0; i < items.count; i++) {
        NSDictionary *item = items[i];
        NSString *key = SGRSpotifyMenuKey(layoutKey, item[@"title"], item[@"identifier"], ids);
        if ([layout[@"hidden"] containsObject:key]) continue;
        if (![layout[@"main"] containsObject:key]) [others addObject:paths[i]];
        else {
            if (!slots[key]) slots[key] = [NSMutableArray array];
            [slots[key] addObject:paths[i]];
        }
    }
    slots[@"spotify"] = others;
    NSMutableArray *ordered = [NSMutableArray array];
    for (NSString *key in layout[@"main"]) if (slots[key]) [ordered addObjectsFromArray:slots[key]];
    return ordered.count && ![ordered isEqual:paths] ? ordered : nil;
}

void SGSheetMenuUpdate(UITableView *table, NSString *layoutKey) {
    id binder = table.dataSource;
    if (![binder isMemberOfClass:%c(_TtCE24ContextMenu_InternalImplO23ContextMenu_InternalAPI15ContextMenuItem11TableBinder)]
        || table.delegate != binder || table.numberOfSections != SectionCount || SGSheetMenuRead(table)) return;
    NSInteger priority = [table numberOfRowsInSection:Priority];
    if (!priority && ![table numberOfRowsInSection:List]) return;
    SGSheetMenu *menu = [SGSheetMenu new];
    menu.binder = binder;
    objc_setAssociatedObject(table, &kMenu, menu, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableArray *items = [NSMutableArray array], *paths = [NSMutableArray array];
    BOOL readable = NO;
    for (NSInteger section = 0; section < SectionCount; section++) {
        if (section == Signalling) continue;
        for (NSInteger index = 0; index < [table numberOfRowsInSection:section]; index++) {
            NSIndexPath *path = [NSIndexPath indexPathForRow:index inSection:section];
            SGRSheetRow *row = SGRContextMenuReadRow(table, path, NO);
            if ([row.title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) readable = YES;
            [paths addObject:path];
            [items addObject:@{@"title": row.title ?: @"", @"identifier": row.identifier ?: @""}];
        }
    }
    if (objc_getAssociatedObject(table, &kMenu) != menu) return;
    if (!readable) {
        SGSheetMenuWillReload(table);
        return;
    }
    NSArray *ordered = orderedPaths(layoutKey, items, paths);
    if (!ordered || objc_getAssociatedObject(table, &kMenu) != menu) return;
    NSUInteger first = MIN((NSUInteger)priority, ordered.count);
    menu.paths = @[[ordered subarrayWithRange:NSMakeRange(0, first)], @[],
                   [ordered subarrayWithRange:NSMakeRange(first, ordered.count - first)]];
    menu.installing = YES;
    [table reloadData];
    menu.installing = NO;
    [table invalidateIntrinsicContentSize];
}

static NSArray *sourcePaths(id binder, UITableView *table, NSInteger section) {
    SGSheetMenu *menu = objc_getAssociatedObject(table, &kMenu);
    return menu.binder == binder && section != Signalling ? menu.paths[section] : nil;
}

%hook _TtCE24ContextMenu_InternalImplO23ContextMenu_InternalAPI15ContextMenuItem11TableBinder
- (NSInteger)tableView:(UITableView *)table numberOfRowsInSection:(NSInteger)section {
    NSArray *paths = sourcePaths(self, table, section);
    return paths ? paths.count : %orig;
}
- (UITableViewCell *)tableView:(UITableView *)table cellForRowAtIndexPath:(NSIndexPath *)path {
    NSArray *paths = sourcePaths(self, table, path.section);
    return %orig(table, paths ? paths[path.row] : path);
}
- (void)tableView:(UITableView *)table willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)path {
    NSArray *paths = sourcePaths(self, table, path.section);
    %orig(table, cell, paths ? paths[path.row] : path);
}
%end
