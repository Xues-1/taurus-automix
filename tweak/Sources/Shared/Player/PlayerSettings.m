// The player's settings that do not depend on the look: the Lock Screen page and its flags.
#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "PlayerSettings.h"
#import "DJQueue.h"
#import "Shared/AnimatedArtwork/AnimatedArtwork.h"
#import "Shared/LockScreenArtwork/LockScreenArtwork.h"

SGModSection *SGDJSettingsSection(void) {
    SGModRow *queue = SGSwitchRow(SGL(@"settings.dj.queue", @"DJ queue"),
        SGL(@"settings.dj.queue_detail", @"Show the DJ's upcoming tracks in the queue"), SGKeyDJQueue);
    SGModRow *button = SGSwitchRow(SGL(@"settings.dj.button", @"Next DJ Set button"),
        SGL(@"settings.dj.button_detail", @"Show Next DJ Set beside Edit in the DJ queue"), SGKeyDJQueuePickButton);
    button.waitsOn = SGKeyDJQueue;
    button.visible = ^BOOL { return SGEnabled(SGKeyDJQueue); };
    NSArray *modes = @[SGL(@"settings.dj.skip", @"Skip to next DJ segment"), SGL(@"settings.dj.request", @"Let DJ pick (request)")];
    SGModRow *action = SGChoiceRow(SGL(@"settings.dj.action", @"Next DJ Set action"),
        SGL(@"settings.dj.action_detail", @"Choose what the queue button does"), SGKeyDJQueueSetMode,
        modes, SGDJQueueSetModeSkip);
    SGSearchKeywords(action, [modes componentsJoinedByString:@" "]);
    action.visible = ^BOOL { return SGEnabled(SGKeyDJQueue) && SGEnabled(SGKeyDJQueuePickButton); };
    action.choiceNotes = @[SGL(@"settings.dj.skip_note", @"Start the next segment without sending a request."),
        SGL(@"settings.dj.request_note", @"Ask DJ for a new mix based on your taste. The request is sent in English.")];
    SGSearchKeywords(queue, SGL(@"settings.dj.keywords", @"AI DJ reorder remove upcoming tracks"));
    return SGNotedSection(SGL(@"settings.dj.section", @"DJ"), @[queue, button, action],
        SGL(@"settings.dj.footer", @"Reorder or remove tracks on Spotify's DJ queue page. Restart after changing DJ queue. The button and its action update immediately."));
}

UIViewController *SGLockScreenSettingsPage(void) {
    return [[SGModPage alloc] initWithTitle:@"Lock Screen" intro:SGRestartNote sections:@[
        SGSection(@"Controls", @[
            SGFlagRow(@"Like and dislike buttons", @"ios-feature-lockscreen.like_dislike_enabled"),
        ]),
        SGSection(@"Full-screen artwork", SGLockScreenMotionRows()),
    ] footer:nil];
}
