#import <UIKit/UIKit.h>
#import "SGUIMode.h"
#import "SGLog.h"
#import "SGPrefs.h"

BOOL SGRedesignAvailable(void) {
    if (@available(iOS 26.0, *)) return YES;
    return NO;
}

static NSString *const kStarting = SGKeyRedesignStarting;
static const NSTimeInterval kStarted = 15;
static BOOL sg_fellBack;

BOOL SGRedesignFellBack(void) {
    return sg_fellBack;
}

// Below iOS 26 a launch with the redesign leaves a mark that the main queue takes off once it has run
// for a while, or as Spotify first leaves the front, which only a main thread that answers is told of. A
// launch that hung (the watchdog of #37) gets to neither, so the next one finds the mark and starts
// native. ponytail: a force quit from the switcher in the first 15 s, with Spotify still in front until
// then, counts as a hang; a hang later on is not caught.
static BOOL startsUntested(void) {
    NSUserDefaults *store = NSUserDefaults.standardUserDefaults;
    id previous = [store objectForKey:kStarting];
    if (previous) {
        [store removeObjectForKey:kStarting];
        SGSetEnabled(SGKeyRedesign, NO);
        SGSetEnabled(SGKeyRedesignUntested, NO);
        if (![store synchronize]) SGLog(@"ui: could not persist native recovery");
        sg_fellBack = YES;
        SGLog(@"ui: untested launch stopped at %@; recovering to Native",
              [previous isKindOfClass:NSString.class] ? previous : @"loaded");
        return NO;
    }
    [store setObject:@"loaded" forKey:kStarting];
    // The watchdog can kill this opt-in launch before an asynchronous defaults flush.
    if (![store synchronize]) SGLog(@"ui: could not persist the untested launch marker");
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSMutableArray *tokens = [NSMutableArray array];
    __block BOOL finished = NO;
    dispatch_block_t finish = ^{
        if (finished) return;
        finished = YES;
        for (id token in tokens) [center removeObserver:token];
        [tokens removeAllObjects];
        [store removeObjectForKey:kStarting];
        if (![store synchronize]) SGLog(@"ui: could not clear the untested launch marker");
    };
    for (NSString *name in @[UIApplicationDidFinishLaunchingNotification, UIApplicationDidBecomeActiveNotification,
                             UIApplicationWillResignActiveNotification, UIApplicationDidEnterBackgroundNotification,
                             SGWillRestartNotification]) {
        [tokens addObject:[center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            if (finished) return;
            if ([name isEqual:UIApplicationDidBecomeActiveNotification]) {
                if ([store objectForKey:kStarting]) [store setObject:@"active" forKey:kStarting];
            } else if ([name isEqual:UIApplicationDidFinishLaunchingNotification] &&
                       UIApplication.sharedApplication.applicationState != UIApplicationStateBackground) {
                if ([store objectForKey:kStarting]) [store setObject:@"launched" forKey:kStarting];
            } else finish();
        }]];
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kStarted * NSEC_PER_SEC)), dispatch_get_main_queue(), finish);
    return YES;
}

BOOL SGRedesignedUI(void) {
    static BOOL on;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        on = SGRedesignedUIStored() && (SGRedesignAvailable() || startsUntested());
        SGLog(@"ui: %@%@", on ? @"redesigned" : @"native", SGRedesignAvailable() ? @"" : on ? @" (untested below iOS 26)" : @" (the redesign needs iOS 26)");
    });
    return on;
}

BOOL SGNativeUI(void) {
    return !SGRedesignedUI();
}

BOOL SGRedesignedUIStored(void) {
    // The stored switch is left alone rather than turned off: a phone updated to iOS 26 gets the
    // redesign it was last asked for back. Below 26 it counts only with the warning accepted.
    return SGFlag(SGKeyRedesign, NO) && (SGRedesignAvailable() || SGFlag(SGKeyRedesignUntested, NO));
}
