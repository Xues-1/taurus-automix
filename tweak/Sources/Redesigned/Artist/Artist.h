// The artist redesign: Spotify's artist page kept, with its list and its controls, decluttered and given the
// header the playlist and album pages have, so the three read as one app.
//
// The page is TemplateKit's TemplateView, id=creator-page (trees/clean/artist/01.txt:26, recorded
// 2026-09-16), not the album's CreativeWorkTemplateView: its header is an ImageHeaderView, the photo, the
// name, the listeners and a row of explore, follow, more, shuffle and play, which Spotify shrinks to a 100pt
// bar pinned at the top as the page scrolls; under it a strip of Music / Video / Merch tabs, each a list.
//
//     ArtistField.x     the photo's field behind the whole page, the page kept clear on it, the tab strip
//                       gone (the Music list is the page), the flags the screen forces
//     ArtistHeader.x    the header: the photo full bleed dissolving into the field, and the Kit's
//                       SGRHeaderInfo over it -- the name, the listeners, shuffle, a white Play and Follow
//     ArtistSections.x  the sections the Music list carries that are not the artist's music: its videos, and
//                       the Artist pick, the Release Countdown and About when asked
//     ArtistFollow.x    whether the artist is followed, from Spotify's collection, for Follow's glyph
//     ArtistSettings.m  the Artists page of Mod Settings: the switches below, and round Play's cut-out and its
//                       accent fill (SGRKeyArtistCutOutPlay, SGRKeyAccentPlay in Kit/SGRHeaderInfo.h)
//
// Every hook installs only while Redesigned UI is on (SGRedesignedUI); the native look's do not then.
// Threading: main thread only.
#import <UIKit/UIKit.h>

// Apple Music's logo in place of the artist's name (ArtistHeader.x); on until switched off.
#define SGRKeyArtistLogo @"spotifyglass.redesign.artist.logo"
// Motion is independent of the still-photo choice. On / off respectively.
#define SGRKeyArtistMotion @"spotifyglass.redesign.artist.motion"
#define SGRKeyArtistApplePhoto @"spotifyglass.redesign.artist.applePhoto"
// What the redesign takes off the page, on until switched off: the videos in the Music list (ArtistSections.x)
// and the Music / Video / Merch strip (ArtistField.x).
#define SGRKeyArtistHideVideos @"spotifyglass.redesign.artist.hide.videos"
#define SGRKeyArtistHideTabs @"spotifyglass.redesign.artist.hide.tabs"
// And off until switched on, as the native look's hides are: the Artist pick, the Release Countdown and About
// sections of the Music list (ArtistSections.x).
#define SGRKeyArtistHidePick @"spotifyglass.redesign.artist.hide.pick"
#define SGRKeyArtistHideCountdown @"spotifyglass.redesign.artist.hide.countdown"
#define SGRKeyArtistHideAbout @"spotifyglass.redesign.artist.hide.about"
// Off by default. Spotify's About shows the count; keep it under the name if the user hides About.
#define SGRKeyArtistListenersInAbout @"spotifyglass.redesign.artist.listenersInAbout"
BOOL SGRArtistListenersInAbout(void);
// Off until switched on: the picture-aware photo, the page's colour picked from the photo's foot with its faces left
// out; the photo itself drawn as it is without it (ArtistHeader.x, Kit/SGRCoverRead.h).
#define SGRKeyArtistAdaptivePhoto @"spotifyglass.redesign.artist.adaptivePhoto"
UIViewController *SGRArtistSettingsPage(void);

// The artist page `view` is on, or nil: the TemplateView with the identifier creator-page.
UIView *SGRArtistPageOf(UIView *view);

// ArtistField.x. The field belongs to the page `view` is on.
//
// The color the page's field is showing, SGRNeutralField() before one has been read.
UIColor *SGRArtistFieldColor(UIView *view);
// The artist's photo, for the page's field to take its color from. The same image again is a no-op.
void SGRArtistSetArtwork(UIView *view, UIImage *image);

// ArtistFollow.x. YES once Spotify's collection has said whether the user follows the page's artist, with
// the answer; NO until then. The first call subscribes for the page's lifetime, and `changed` runs on the
// main thread whenever the answer changes.
BOOL SGRArtistFollowing(UIView *page, NSString *moreIdentifier, BOOL *following, void (^changed)(void));
NSString *SGRArtistURI(UIView *page, NSString *moreIdentifier);
// ArtistHeader.x. The artist of the page `page` (an SGRArtistPageOf), by SGRArtistURI from its header's ⋯, and the
// name the header shows in `name` when asked; nil until the header has laid out on this page.
NSString *SGRArtistPageArtist(UIView *page, NSString **name);
// Posted, with the page as the object, when the header's pass finds SGRArtistPageArtist's answer changed, from nil too.
#define SGRArtistPageArtistDidChange @"SGRArtistPageArtistDidChange"
