// Player settings shared by both looks.
#import <UIKit/UIKit.h>

// Hides Spotify's "Switch to video" chip from the player.
#define SGKeyHideVideoSwitch @"spotifyglass.hideVideoSwitch"

@class SGModSection;
SGModSection *SGDJSettingsSection(void);
UIViewController *SGLockScreenSettingsPage(void);
