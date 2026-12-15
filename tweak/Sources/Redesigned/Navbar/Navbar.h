// The redesign's navbar: the glass tab bar (TabBar.x) over Spotify's own, composed from its own list
// (Navbar.x, NavbarLayout.m), which the redesign keeps apart from the native look's: an ordered list of
// entries, each a dictionary. An entry with a URI is a tab of the mod's own; one without names
// one of Spotify's, by the label under its icon. No list at all is Spotify's order, all shown.
#import <UIKit/UIKit.h>

#define SGRKeyNavbar @"spotifyglass.redesign.navbar"
// Icons only on the glass bar. On unless set; applies as soon as the bar lays out again.
#define SGRKeyNavbarHideLabels @"spotifyglass.redesign.navbar.hideLabels"
// The redesign's black fade under the glass bar and the now playing bar (TabBar.x's SGRBarFade). On unless switched
// off; applies as soon as the bar lays out again. Spotify's own fade under its bar stays off either way.
#define SGRKeyNavbarFade @"spotifyglass.redesign.navbar.fade"
// Apple symbols: the glass bar draws each of Spotify's own tabs with an SF Symbol for the page it opens (TabBar.x), on
// the bar, the Tab bar page's preview and its list; a tab of the mod's own keeps the icon picked for it. On unless
// switched off; applies as soon as the bar lays out again.
#define SGRKeyNavbarSymbols @"spotifyglass.redesign.navbar.symbols"

extern NSString *const SGRNavbarID;      // NSString, the entry's identity
extern NSString *const SGRNavbarTitle;   // NSString, the name in the settings list and under the icon
extern NSString *const SGRNavbarURI;     // NSString, the mod's own tabs only: what a tap opens
extern NSString *const SGRNavbarIcon;    // NSString, an SPTEncoreIcon class method such as "podcasts", or an SF Symbol
extern NSString *const SGRNavbarIconSet; // NSString, SGTabIconSetSymbols when the icon is an SF Symbol; none is Encore
extern NSString *const SGRNavbarHidden;  // NSNumber
NSArray<NSDictionary *> *SGRNavbarLayout(void);
void SGRSetNavbarLayout(NSArray<NSDictionary *> *layout);
// Raw stored arrays; the editor and the composer use SGRReadNavbarGroups to resolve legacy ownership.
NSArray<NSDictionary *> *SGRNavbarSplit(void);
void SGRSetNavbarSplit(NSArray<NSDictionary *> *split);
typedef NSArray<NSMutableArray<NSDictionary *> *> SGRNavbarGroups;
SGRNavbarGroups *SGRReadNavbarGroups(NSUserDefaults *store, NSArray *stock);
NSArray<NSArray<NSDictionary *> *> *SGRVisibleNavbarGroups(SGRNavbarGroups *groups, NSArray *stock, BOOL custom, BOOL *fallback);
void SGRSaveNavbarGroups(SGRNavbarGroups *groups);
NSString *SGRNavbarEntryTitle(NSDictionary *entry);
NSDictionary *SGRTabPresentation(UIView *source);
NSString *SGRLastStockID(UIView *source);
// Spotify's own tabs in Spotify's order, as Navbar.x last saw them on the bar.
NSArray<NSString *> *SGRNavbarStock(void);
void SGRSetNavbarStock(NSArray<NSString *> *stock);
// Only a source that has never supplied a label needs a numeric slot, for rendering only.
void SGRObserveNavbarStock(NSArray *slots, BOOL fullyLabelled);
NSArray *SGRCurrentNavbarStock(BOOL includeAnonymousSlots);
extern NSNotificationName const SGRNavbarStockDidChange;
// What each of Spotify's own tabs opens (a spotify: URI), by the name under its icon, from the list of tabs Spotify
// reads as Navbar.x last saw it this run: the name changes with the app's language, the page does not. Main thread only.
// The setter takes them from any thread, as Spotify reads its list on a thread of its choosing: on the main queue it
// keeps them and lays the bar out again (SGRRefreshTabBar) when they differ from those kept.
NSDictionary<NSString *, NSString *> *SGRNavbarStockURIs(void);
void SGRSetNavbarStockURIs(NSDictionary<NSString *, NSString *> *urisByTitle);
// The SF Symbol for each page Spotify's tabs open, keyed by every URI Spotify opens that page by (NavbarLayout.m).
NSDictionary<NSString *, NSString *> *SGRNavbarPageSymbols(void);
// Whether two spotify: URIs open the same page: the same URI, or two names SGRNavbarPageSymbols gives one page.
BOOL SGRNavbarSamePage(NSString *uri, NSString *other);
// What a tab of the mod's own opens: its URI as typed or pasted, share links made spotify: URIs, and
// the URIs of presets that never opened (spotify:collection:playlists, up to 0.20) moved to the ones
// that replaced them, so a tab saved back then works without being added again.
NSURL *SGRNavbarTabURL(NSString *uri);

// Navbar.x, called from the tab bar's layout passes in TabBar.x.
@interface SGRTabItemViews : NSObject
@property (nonatomic, readonly) UILabel *label;
@property (nonatomic, readonly) UIView *icon, *sizingIcon;
@end
typedef NSMapTable<UIView *, SGRTabItemViews *> SGRTabItemPass;
SGRTabItemViews *SGRTabViewsFor(UIView *item, SGRTabItemPass *pass);
void SGRComposeTabBar(UIView *tabBar, SGRTabItemPass *pass);
// Visible sources in their composed order, including custom tabs awaiting their first stack layout.
NSArray<UIView *> *SGRComposedTabItems(UIView *tabBar);
// Lays the bar out again after the Navbar page changes something, so it does not wait for a touch.
void SGRRefreshTabBar(void);
// Whether a tab of the composed row is one of the split tabs at its trailing end, for TabBar.x's second bar.
BOOL SGRTabIsApart(UIView *item);
// The tab of the mod's own whose page is on screen, which the glass bar shows selected; nil when none is.
UIView *SGRNavbarLitTab(void);
// A tap on one of Spotify's tabs: no tab of the mod's own is lit any more.
void SGRNavbarForgetTab(void);

// The glass bar minimizes as a page scrolls down (TabBarMinimize.x): it shrinks to two of its tabs, the
// now playing card coming down between them. On unless switched off; read as each scroll goes.
#define SGRKeyNavbarMinimize @"spotifyglass.redesign.navbar.minimize"
#define SGRKeyNavbarExpandOnScrollUp @"spotifyglass.redesign.navbar.minimize.expandOnScrollUp"
#define SGRKeyNavbarLensAccent @"spotifyglass.redesign.tabbar.accent"
BOOL SGRLegacyNowPlayingHeld(void);
BOOL SGRTabBarMinimized(void);
// TabBar.x lays both bars out for it, the now playing bar in the same animation, at once; asked for inside an
// animation, on the main queue's next turn (SGRTabBarMinimized changes then too). `animated` NO is a cut, made
// at once.
void SGRSetTabBarMinimized(BOOL minimized, BOOL animated);
// The room between the minimized bar's two tabs, `height` high and centered on them, in `host`'s
// coordinates: where the now playing card goes. CGRectNull while the bar is not minimized or not on screen.
CGRect SGRTabBarInlineSlot(UIView *host, CGFloat height);
// The full compact glass row in `view`'s coordinates, even when fewer tabs narrow UIKit's platter or the bar is
// minimized. The expanded card uses its x edges. CGRectNull without a view, attached compact bar or usable row.
CGRect SGRTabBarGlassRow(UIView *view);

// A tab's glyph as the glass bar draws it, white, filled when `active` (TabBar.x), Apple symbols' SF Symbol for one of
// Spotify's while that is on, for the Tab bar page.
UIImage *SGRNavbarGlyph(NSDictionary *entry, BOOL active);
// The automatic display name; never a substitute for the observed stock ID.
NSString *SGRStockTabTitle(NSString *title);
// Lets a laid out bar's titles shrink a little before UIKit cuts them short (TabBar.x), for the page's preview too.
void SGRShrinkTabTitles(UIView *bar);
// The fade under the bars (TabBar.x), for the page's preview too: how far above the glass bar's top it starts, and
// its ramp of black, drawn on `layer` from its top to its foot.
extern const CGFloat SGRBarFadeAbovePt;
void SGRStyleBarFade(CAGradientLayer *layer);
// After SGRKeyNavbarFade changes (TabBar.x): the glass's bar lays out again, so the fade goes or comes at once.
void SGRRefreshBarFade(void);

UIViewController *SGRNavbarSettingsPage(void);   // the tab editor, in Mod Settings
