// Spotify's preferences object: made on Spotify's core thread at launch, and read only when Settings > Playback
// opens, so its getters are too late to capture it. Captured in every launch, since AutoMix's switch takes effect
// without a restart.
#import "Core/SGCore.h"
#import "Shared/AutoMix/AutoMix.h"
#import "Shared/Lossless/LosslessQuality.h"
#import "Shared/Lossless/SGLossless.h"
#import "SpotifyPrefs.h"
#import "Core/SGRuntime.h"

static __weak SPTPreferences *sg_preferences, *sg_loaded;

SPTPreferences *SGSpotifyPreferences(void) {
    SPTPreferences *preferences = sg_preferences;
    // The playback speed is the user's one setting that is never 0, so it tells the settings loaded from not yet.
    if (preferences && preferences != sg_loaded && preferences.playbackSpeed > 0) sg_loaded = preferences;
    return preferences == sg_loaded ? preferences : nil;
}

static const NSTimeInterval kFirstCheck = 0.5, kLastCheck = 8;
static __weak SPTPreferences *sg_reconciled;
static BOOL sg_checkPending;

static void reconcileWhenLoaded(NSTimeInterval delay) {
    SPTPreferences *preferences = sg_preferences;
    if (!preferences || preferences == sg_reconciled || sg_checkPending) return;
    if (!SGSpotifyPreferences()) {
        if (delay > kLastCheck) return;
        sg_checkPending = YES;
        __weak SPTPreferences *pending = preferences;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            sg_checkPending = NO;
            reconcileWhenLoaded(pending == sg_preferences ? delay * 2 : kFirstCheck);
        });
        return;
    }
    sg_reconciled = preferences;
    SGLog(@"spotify prefs: the user's settings are in");
    // Lowered when Spotify last quit, and lossless is off now: nothing else would put it back.
    if (!SGHidden(SGKeyLossless)) SGLosslessLowerQuality(NO);
    SGAutoMixPreferencesAvailable(preferences);
}

%hook _TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation
- (id)initWithScheduler:(id)scheduler {
    id made = %orig;
    if (![made isKindOfClass:NSClassFromString(@"_TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation")]) return made;
    sg_preferences = made;
    dispatch_async(dispatch_get_main_queue(), ^{ reconcileWhenLoaded(kFirstCheck); });
    return made;
}
%end

%ctor {
    Class cls = NSClassFromString(@"_TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation");
    if (!SGMethodMatches(class_getInstanceMethod(cls, @selector(initWithScheduler:)), "@", @[@"@"]) ||
        !SGMethodMatches(class_getInstanceMethod(cls, @selector(playbackSpeed)), @encode(NSInteger), @[])) {
        SGLog(@"spotify prefs: readiness API unavailable");
        return;
    }
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification object:nil
        queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) { reconcileWhenLoaded(kFirstCheck); }];
    SGRequireClasses(@[@"_TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation"]);
}
