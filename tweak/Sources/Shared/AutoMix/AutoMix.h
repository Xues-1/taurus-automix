// AutoMix (Mod Settings > AutoMix), under either look: Spotify's own Automix and Crossfade, which its player core
// does by itself, set from one page. Every write goes through Spotify's preferences object, so Settings >
// Playback reads the same values. The mod keeps only what Spotify has no setting for: the switch, the style to
// apply while it is off, and the settings it found when it was turned on.
//
// Turning the switch off puts Spotify's three settings back as they were when it was turned on. While it is on,
// both pages write the same object, so a change made in Spotify's Playback page counts as AutoMix's and goes too.
//
//     AutoMix.x           Spotify's product state, captured; the switch's writes, through Shared/SpotifyPrefs;
//                         the probe, one log line per track change while the switch is on
//     AutoMixSettings.m   its page
//     SGTransitionFacts   cached, read-only facts about the playing -> next transition
#import <UIKit/UIKit.h>
#import "SGTransitionFacts.h"

#define SGKeyAutoMix @"spotifyglass.automix"
// SGAutoMixStyle, applied as the switch goes on and kept while it is off.
#define SGKeyAutoMixStyle @"spotifyglass.automix.style"
#define SGKeyAutoMixLength @"spotifyglass.automix.length"
// Spotify's [automix, crossfade, crossfade time] from before the switch went on; set only while it is on.
#define SGKeyAutoMixSaved @"spotifyglass.automix.saved"
#define SGKeyAutoMixSmartShuffle @"spotifyglass.automix.smartShuffle"
#define SGKeyAutoMixPreserveQueue @"spotifyglass.automix.preserveQueue"
#define SGKeyAutoMixEchoOut @"spotifyglass.automix.echoOut"
#define SGKeyAutoMixDualDeck @"spotifyglass.automix.dualDeck"

extern NSNotificationName const SGAutoMixStatusDidChangeNotification;

typedef NS_ENUM(NSInteger, SGAutoMixStyle) { SGAutoMixBeatMatched, SGAutoMixCrossfade };

// Spotify's own playback settings, read and written through its preferences object.
typedef struct {
    BOOL automix;
    BOOL crossfade;
    NSInteger milliseconds;   // the crossfade's length; Spotify's slider moves in whole seconds
} SGTransitionSettings;

// NO until Spotify has read its user's settings, a few seconds into the launch (SGSpotifyPreferences).
BOOL SGTransitionSettingsRead(SGTransitionSettings *settings);
BOOL SGTransitionSettingsWrite(SGTransitionSettings settings);
// Main thread, object nil: one of the three settings was set, by either page or by Spotify itself.
FOUNDATION_EXPORT NSNotificationName const SGTransitionSettingsDidChangeNotification;

// The switch's work: saves Spotify's settings and applies the style, or puts them back.
void SGAutoMixApply(BOOL on);
// Main thread, once Spotify's settings are read: SGAutoMixApply for a switch flipped before they were.
void SGAutoMixReconcile(void);
// The style in effect: Spotify's Automix while the switch is on, the stored one while it is off.
SGAutoMixStyle SGAutoMixCurrentStyle(void);
void SGAutoMixSetStyle(SGAutoMixStyle style);
void SGAutoMixSetSeconds(NSInteger seconds);
// YES on a Premium account, or a Free one under Spoof Premium; YES too before the product state is known.
BOOL SGAutoMixAccountAllows(void);

UIViewController *SGAutoMixSettingsPage(void);
NSString *SGAutoMixSummary(void);   // On or Off, beside the root page's row

// Tier-1 & Tier-2 AutoMix engine APIs
BOOL SGAutoMixEnabled(void);
BOOL SGAutoMixSupportedVersion(NSString *version);
BOOL SGAutoMixRuntimeABISupported(void);
BOOL SGAutoMixTier1Supported(void);
BOOL SGAutoMixContextAllowed(NSString *uri);
NSInteger SGAutoMixBlendSeconds(void);
BOOL SGAutoMixUsesBeatMatching(void);
BOOL SGAutoMixSmartShuffleEnabled(void);
BOOL SGAutoMixPreserveHandQueue(void);
BOOL SGAutoMixEchoOutEnabled(void);
BOOL SGAutoMixDualDeckEnabled(void);
BOOL SGAutoMixTrackAllowed(NSString *uri, NSString *provider);
BOOL SGAutoMixHasTransition(NSDictionary *metadata);
NSDictionary *SGAutoMixContextMetadata(NSString *uri, NSDictionary *metadata);
id SGAutoMixCopyContext(id context);
id SGAutoMixCopyRequest(id request, BOOL nested);
id SGAutoMixForcedFlagValue(NSString *key);
NSData *SGAutoMixConfiguration(NSData *configuration);

void SGAutoMixPreferencesAvailable(id preferences);
void SGAutoMixPreferenceChanged(id preferences, NSString *key, id value);
void SGAutoMixPlayerStateChanged(id state);
void SGAutoMixPlayerAvailable(id player);
BOOL SGAutoMixApplyCurrentPlayback(void);
BOOL SGAutoMixPreviewTransition(void);
void SGAutoMixSettingsChanged(void);
void SGAutoMixRestorePreferences(void);
NSString *SGAutoMixStatus(void);
NSString *SGAutoMixLastTransition(void);
NSString *SGAutoMixTransitionDetails(void);
id SGAutoMixSpotifyPreferences(void);
void SGAutoMixTriggerSmartShuffle(BOOL interactive);
void SGAutoMixSwitchToCrossfadeFallback(void);
NSString *SGAutoMixTelemetrySummary(void);
NSString *SGAutoMixShuffleStatus(void);
BOOL SGAutoMixMixWindow(double *outStart, double *outEnd, NSString **outNext);
