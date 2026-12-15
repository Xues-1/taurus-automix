#import "SGRPalette.h"

#define SGRPlayingColourDidChangeNotification @"spotifyglass.redesign.playingColourDidChange"

@interface SGRPalette (PlayingColour)
// Main thread. Starts following on first use; nil until the current track's artwork has a tint.
+ (UIColor *)playingColour;
@end
