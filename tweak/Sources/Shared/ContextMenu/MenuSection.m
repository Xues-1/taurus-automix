#import "Core/SGLocalize.h"
#import "Settings/SGModPage.h"
#import "MenuLayout.h"
#import "MenuSettings.h"

static SGModRow *menuEditor(NSString *layoutKey, NSString *title) {
    SGModRow *row = SGPageRow(title, ^{ return SGRMenuSettingsPage(layoutKey, title); });
    row.value = ^NSString *{
        SGRMenuLayout *layout = SGRMenuLayoutForKey(layoutKey);
        if (SGRMenuLayoutIsDefault(layoutKey, layout)) return SGL(@"menu.default", @"Default");
        if (layout[@"hidden"].count)
            return [NSString stringWithFormat:SGL(@"menu.hidden_count", @"%lu hidden"), (unsigned long)layout[@"hidden"].count];
        if ([layout[@"more"] containsObject:@"spotify"]) layout = SGRMenuEditorLayout(layoutKey, [NSMutableDictionary dictionary]);
        if (!layout[@"more"].count) return SGL(@"menu.custom", @"Custom");
        return [NSString stringWithFormat:SGL(@"menu.more_count", @"%lu in More"), (unsigned long)layout[@"more"].count];
    };
    row.searchKeywords = SGL(@"menu.keywords", @"reorder\nmore\nhide\nSpotify options");
    return SGWithSymbol(SGSearchIdentified(row, layoutKey), @"ellipsis.circle");
}

SGModSection *SGMenuSection(BOOL redesigned) {
    NSMutableArray *rows = [NSMutableArray array];
    if (redesigned) [rows addObject:menuEditor(SGRKeyPlayerMenuLayout, SGL(@"menu.player", @"Player menu"))];
    [rows addObject:menuEditor(SGKeyTrackMenuLayout, SGL(@"menu.track", @"Track menu"))];
    [rows addObject:menuEditor(redesigned ? SGRKeyAlbumMenuLayout : SGKeyNativeAlbumMenuLayout, SGL(@"menu.album", @"Album menu"))];
    [rows addObject:menuEditor(redesigned ? SGRKeyPlaylistMenuLayout : SGKeyNativePlaylistMenuLayout, SGL(@"menu.playlist", @"Playlist menu"))];
    if (redesigned) {
        SGModRow *icons = SGSwitchRow(SGL(@"menu.icons", @"Show menu icons"),
            SGL(@"menu.icons_hint", @"Show icons beside menu items. Changes apply immediately."), SGRKeyMenuIcons);
        icons.readSwitch = ^BOOL { return SGRShowMenuIcons(); };
        [rows addObject:SGWithSymbol(icons, @"list.bullet")];
    }
    return SGSection(SGL(@"menu.section", @"Menus"), rows);
}
