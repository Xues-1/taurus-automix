// The saved composition of the redesign's bar, as NSUserDefaults property lists, apart from the native look's.
#import "Navbar.h"
#import "Shared/Navigation/Links.h"

NSString *const SGRNavbarID = @"id";
NSString *const SGRNavbarTitle = @"title";
NSString *const SGRNavbarURI = @"uri";
NSString *const SGRNavbarIcon = @"icon";
NSString *const SGRNavbarIconSet = @"iconSet";
NSString *const SGRNavbarHidden = @"hidden";

static NSString *const kNavbarLayout = @"spotifyglass.redesign.navbar.layout";
static NSString *const kNavbarStock = @"spotifyglass.redesign.navbar.stock";
static NSString *const kNavbarSplit = @"spotifyglass.redesign.navbar.apart";
static NSString *const kNavbarSplitWas = @"spotifyglass.redesign.navbar.split";

// Only property list types go in, so a corrupt read cannot be anything but an array of dictionaries.
static NSArray *listOfKind(NSUserDefaults *store, NSString *key, Class kind) {
    NSArray *list = [store arrayForKey:key];
    for (id item in list) if (![item isKindOfClass:kind]) return @[];
    return list ?: @[];
}

NSArray<NSDictionary *> *SGRNavbarLayout(void) {
    return listOfKind(NSUserDefaults.standardUserDefaults, kNavbarLayout, NSDictionary.class);
}

void SGRSetNavbarLayout(NSArray<NSDictionary *> *layout) {
    [NSUserDefaults.standardUserDefaults setObject:layout ?: @[] forKey:kNavbarLayout];
}

static NSDictionary *stockEntry(id ident) {
    return [ident isKindOfClass:NSString.class] ? @{SGRNavbarID:ident, SGRNavbarTitle:ident} : @{SGRNavbarID:ident};
}

SGRNavbarGroups *SGRReadNavbarGroups(NSUserDefaults *store, NSArray *stock) {
    NSMutableArray *main = [NSMutableArray array], *apart = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    NSMutableOrderedSet *legacy = [NSMutableOrderedSet orderedSet];
    if (![store objectForKey:kNavbarSplit])
        [legacy addObjectsFromArray:listOfKind(store, kNavbarSplitWas, NSString.class)];
    for (NSDictionary *entry in listOfKind(store, kNavbarSplit, NSDictionary.class)) {
        NSString *ident = entry[SGRNavbarID];
        if (![ident isKindOfClass:NSString.class] || [seen containsObject:ident]) continue;
        [seen addObject:ident];
        [apart addObject:entry];
    }
    for (NSDictionary *entry in listOfKind(store, kNavbarLayout, NSDictionary.class)) {
        NSString *ident = entry[SGRNavbarID];
        if (![ident isKindOfClass:NSString.class] || [seen containsObject:ident]) continue;
        [seen addObject:ident];
        BOOL moved = [legacy containsObject:ident] && ![entry[SGRNavbarHidden] boolValue];
        [legacy removeObject:ident];
        [(moved ? apart : main) addObject:entry];
    }
    for (id ident in stock) {
        if ([seen containsObject:ident]) continue;
        [seen addObject:ident];
        [([legacy containsObject:ident] ? apart : main) addObject:stockEntry(ident)];
        [legacy removeObject:ident];
    }
    for (NSString *ident in legacy) [apart addObject:stockEntry(ident)];
    return @[main, apart];
}

NSArray<NSArray<NSDictionary *> *> *SGRVisibleNavbarGroups(SGRNavbarGroups *groups, NSArray *stock, BOOL custom, BOOL *fallback) {
    NSMutableArray *main = [NSMutableArray array], *apart = [NSMutableArray array];
    if (custom) for (NSUInteger i = 0; i < groups.count; i++) {
        for (NSDictionary *entry in groups[i]) {
            if ([entry[SGRNavbarHidden] boolValue] || (!entry[SGRNavbarURI] && ![stock containsObject:entry[SGRNavbarID]])) continue;
            [(i ? apart : main) addObject:entry];
        }
    }
    BOOL empty = !main.count && !apart.count;
    if (fallback) *fallback = custom && empty && stock.count;
    if (empty) for (id ident in stock) [main addObject:stockEntry(ident)];
    return @[main, apart];
}

void SGRSaveNavbarGroups(SGRNavbarGroups *groups) {
    CFPreferencesSetMultiple((__bridge CFDictionaryRef)@{kNavbarLayout:groups[0], kNavbarSplit:groups[1]},
                             (__bridge CFArrayRef)@[kNavbarSplitWas], kCFPreferencesCurrentApplication,
                             kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    SGRRefreshTabBar();
}

NSString *SGRStockTabTitle(NSString *title) {
    if (![title isEqual:@"검색하기"]) return title;
    NSString *uri = SGRNavbarStockURIs()[title];
    return [uri isEqual:@"spotify:search"] || [uri isEqual:@"spotify:find"] ? @"검색" : title;
}

NSString *SGRNavbarEntryTitle(NSDictionary *entry) {
    NSString *title = entry[SGRNavbarTitle], *ident = entry[SGRNavbarID];
    if (![ident isKindOfClass:NSString.class]) return nil;
    if (entry[SGRNavbarURI]) return title.length ? title : entry[SGRNavbarURI];
    if (title.length && ![title isEqual:ident]) return title;
    return SGRStockTabTitle(ident);
}

NSArray<NSDictionary *> *SGRNavbarSplit(void) {
    return listOfKind(NSUserDefaults.standardUserDefaults, kNavbarSplit, NSDictionary.class);
}

void SGRSetNavbarSplit(NSArray<NSDictionary *> *split) {
    [NSUserDefaults.standardUserDefaults setObject:split ?: @[] forKey:kNavbarSplit];
}

NSArray<NSString *> *SGRNavbarStock(void) {
    return listOfKind(NSUserDefaults.standardUserDefaults, kNavbarStock, NSString.class);
}

void SGRSetNavbarStock(NSArray<NSString *> *stock) {
    [NSUserDefaults.standardUserDefaults setObject:stock ?: @[] forKey:kNavbarStock];
}

NSNotificationName const SGRNavbarStockDidChange = @"SGRNavbarStockDidChange";
static NSArray *sg_stockSlots, *sg_stockIDs;
static BOOL sg_fullyLabelled;

void SGRObserveNavbarStock(NSArray *slots, BOOL fullyLabelled) {
    if ([slots isEqual:sg_stockSlots] && fullyLabelled == sg_fullyLabelled) return;
    sg_stockSlots = [slots copy];
    sg_fullyLabelled = fullyLabelled;
    NSMutableArray *ids = [NSMutableArray array];
    for (id key in slots) if ([key isKindOfClass:NSString.class]) [ids addObject:key];
    sg_stockIDs = ids;
    if (fullyLabelled && slots.count && ![slots isEqual:SGRNavbarStock()]) SGRSetNavbarStock(slots);
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:SGRNavbarStockDidChange object:nil];
    });
}

NSArray *SGRCurrentNavbarStock(BOOL includeAnonymousSlots) {
    return (includeAnonymousSlots ? sg_stockSlots : sg_stockIDs) ?: SGRNavbarStock();
}

// Read again from Spotify every launch, so it is not stored. Read and written on the main thread only.
static NSDictionary<NSString *, NSString *> *sg_stockURIs;

NSDictionary<NSString *, NSString *> *SGRNavbarStockURIs(void) {
    return sg_stockURIs ?: @{};
}

// Search's page is spotify:find on 9.1.90 and spotify:search on 9.2.0. 9.1.90 opens Create as the playlist creation
// container; spotify:create-menu is the same page by the name the router also takes.
NSDictionary<NSString *, NSString *> *SGRNavbarPageSymbols(void) {
    return @{
        @"spotify:home": @"house",
        @"spotify:find": @"magnifyingglass",
        @"spotify:search": @"magnifyingglass",
        @"spotify:collection": @"books.vertical",
        @"spotify:internal:playlist-creation-container": @"plus",
        @"spotify:create-menu": @"plus",
    };
}

BOOL SGRNavbarSamePage(NSString *uri, NSString *other) {
    if (!uri || !other) return NO;
    if ([uri isEqualToString:other]) return YES;
    NSString *symbol = SGRNavbarPageSymbols()[uri];
    return symbol && [symbol isEqualToString:SGRNavbarPageSymbols()[other]];
}

void SGRSetNavbarStockURIs(NSDictionary<NSString *, NSString *> *urisByTitle) {
    NSDictionary<NSString *, NSString *> *uris = [urisByTitle copy] ?: @{};
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGRSetNavbarStockURIs(uris); });
        return;
    }
    if ([uris isEqualToDictionary:SGRNavbarStockURIs()]) return;
    sg_stockURIs = uris;
    SGRRefreshTabBar();
}

NSURL *SGRNavbarTabURL(NSString *uri) {
    NSURL *url = SGSpotifyURIFromText(uri);
    if ([url.absoluteString isEqualToString:@"spotify:collection:playlists"]) return [NSURL URLWithString:@"spotify:playlists"];
    return url;
}
