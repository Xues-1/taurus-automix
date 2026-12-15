#import "Lyrics.h"

NSString *SGLyricsShownTranslationFor(NSString *translation, NSString *shownText);

// Published sheets keep their word clocks until source replacement. Main-thread readers.
SGKaraokeTiming SGKaraokePublishedTiming(NSArray<SGKaraokeLine *> *lines);
NSInteger SGKaraokePublishedLead(NSArray<SGKaraokeLine *> *lines, NSInteger position, NSInteger *msToChange);
