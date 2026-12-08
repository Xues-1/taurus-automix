#import <UIKit/UIKit.h>
#import "Core/SGPrefs.h"

#define SGRKeyHideExplicit @"spotifyglass.redesign.hideExplicit"
#define SGRKeyExplicitBadgeStyle @"spotifyglass.redesign.explicitBadgeStyle"
#define SGRExplicitBadgeDidChangeNotification @"SGRExplicitBadgeDidChange"

typedef NS_ENUM(NSInteger, SGRExplicitBadgeStyle) {
    SGRExplicitBadgeSpotify, SGRExplicitBadgeE, SGRExplicitBadge19, SGRExplicitBadgeHidden
};

static inline SGRExplicitBadgeStyle SGRExplicitBadgeStyleFrom(NSInteger stored, BOOL legacyHide) {
    if (stored >= SGRExplicitBadgeSpotify && stored <= SGRExplicitBadgeHidden) return (SGRExplicitBadgeStyle)stored;
    return legacyHide ? SGRExplicitBadgeHidden : SGRExplicitBadgeSpotify;
}

static inline SGRExplicitBadgeStyle SGRExplicitBadgeStyleNow(void) {
    return SGRExplicitBadgeStyleFrom(SGInt(SGRKeyExplicitBadgeStyle, -1), SGFlag(SGRKeyHideExplicit, NO));
}

static inline UIImage *SGRExplicitBadgeImage(SGRExplicitBadgeStyle style, CGFloat side, UIColor *tint) {
    if (side <= 0 || (style != SGRExplicitBadgeE && style != SGRExplicitBadge19)) return nil;
    UIImageSymbolConfiguration *size = [UIImageSymbolConfiguration configurationWithPointSize:side];
    UIImage *symbol = [UIImage systemImageNamed:style == SGRExplicitBadgeE ? @"e.square.fill" : @"19.circle"
                              withConfiguration:size];
    if (style == SGRExplicitBadgeE && !tint) return [symbol imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
    UIColor *ink = style == SGRExplicitBadgeE ? tint : [UIColor colorWithRed:243/255.0 green:114/255.0 blue:127/255.0 alpha:1];
    return [symbol imageWithTintColor:ink renderingMode:UIImageRenderingModeAlwaysOriginal];
}

#define SGRKeyAccent @"spotifyglass.redesign.accent"   // 0xRRGGBB
extern NSNotificationName const SGRAccentDidChangeNotification;

UIColor *SGRAccentColor(void);   // nil while Spotify's own green is kept
NSString *SGRAccentLabel(void);  // "#RRGGBB", or the name of Spotify's own
void SGRPickAccent(void);        // the system colour picker over the top of the app, stored on the way out

@class SGModRow;
NSArray<SGModRow *> *SGRAppearanceRows(void);   // the accent colour, for the Appearance card
