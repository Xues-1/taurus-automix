#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "AutoMix.h"

static SGModRow *contextRow(NSString *title, NSString *key) {
    SGModRow *row = SGSwitchRow(title, nil, key);
    row.waitsOn = SGKeyAutoMix;
    row.changed = ^(BOOL on) { SGAutoMixSettingsChanged(); };
    return row;
}

UIViewController *SGAutoMixSettingsPage(void) {
    SGModRow *enabled = SGOptionRow(@"AutoMix", @"Spotify transitions with a crossfade fallback", SGKeyAutoMix);
    enabled.changed = ^(BOOL on) { SGAutoMixSettingsChanged(); };
    SGModRow *length = SGSliderRow(@"Crossfade length", @"Used when no Spotify transition is available",
        1, 12, 1, ^double { return SGAutoMixBlendSeconds(); }, ^(double value) {
            SGSetInt(SGKeyAutoMixLength, (NSInteger)llround(value)); SGAutoMixSettingsChanged();
        }, ^NSString *(double value) { return [NSString stringWithFormat:@"%.0f s", value]; });
    length.waitsOn = SGKeyAutoMix;
    SGModRow *dualDeck = SGSwitchRow(@"On-device dual-deck mix", @"Beat-matched isolator & bass swap for Lossless tracks", SGKeyAutoMixDualDeck);
    dualDeck.waitsOn = SGKeyAutoMix;
    dualDeck.changed = ^(BOOL on) { SGAutoMixSettingsChanged(); };
    SGModRow *echoOut = SGSwitchRow(@"Clash echo-out", @"1/2-beat Track A echo tail into dry Track B on incompatible pairs", SGKeyAutoMixEchoOut);
    echoOut.waitsOn = SGKeyAutoMix;
    echoOut.changed = ^(BOOL on) { SGAutoMixSettingsChanged(); };
    SGModRow *smartShuffle = SGSwitchRow(@"Smart queue shuffle", @"Reorder only the active queue for beat-matched transitions", SGKeyAutoMixSmartShuffle);
    smartShuffle.waitsOn = SGKeyAutoMix;
    SGModRow *preserveQueue = SGSwitchRow(@"Keep hand-queued first", @"Leave songs you manually queued at the front", SGKeyAutoMixPreserveQueue);
    preserveQueue.waitsOn = SGKeyAutoMix;
    SGModRow *optimize = SGActionRow(@"Optimize current queue", @"Score upcoming tracks and reorder the active queue", ^{
        SGAutoMixTriggerSmartShuffle(YES);
    });
    optimize.waitsOn = SGKeyAutoMix;
    return [[SGModPage alloc] initWithTitle:@"AutoMix"
        intro:@"Restart Spotify after enabling AutoMix, then start playback from a playlist or album. Start playback again after changing the context options."
        sections:@[
            SGSection(nil, @[enabled, length, dualDeck, echoOut, smartShuffle, preserveQueue, optimize]),
            SGNotedSection(@"Apply to", @[
                contextRow(@"Playlists", SGKeyAutoMixPlaylists), contextRow(@"Albums", SGKeyAutoMixAlbums),
                contextRow(@"Liked Songs", SGKeyAutoMixLikedSongs), contextRow(@"Artists and radio", SGKeyAutoMixRadio),
                contextRow(@"Queued songs", SGKeyAutoMixQueue), contextRow(@"Autoplay", SGKeyAutoMixAutoplay),
            ], @"Other playback keeps Spotify's own settings. Podcasts, audiobooks, local files and ads are left alone."),
        ] footer:@"Spotify supplies beat-matched transitions for supported songs and contexts. Tier 3A aligns compatible fades to musical bars, and Tier 3B echoes out incompatible tracks cleanly into a dry incoming track."];
}
