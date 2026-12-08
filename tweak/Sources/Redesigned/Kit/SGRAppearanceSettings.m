#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "Settings/SGPageStyle.h"
#import "SGRAccent.h"
#import "Redesigned/Home/Home.h"
#import "Redesigned/Navbar/Navbar.h"

static void chooseColor(NSInteger rgb) {
    NSUserDefaults *store = NSUserDefaults.standardUserDefaults;
    NSArray<NSNumber *> *recent = SGRAccentRecentFrom([store objectForKey:SGRKeyAccentRecent]);
    [store setObject:SGRAccentRecentAdding(recent, rgb, SGRPickedAccentRGB()) forKey:SGRKeyAccentRecent];
    SGSetInt(SGRKeyAccent, rgb);
    SGSetInt(SGRKeyAccentCustom, rgb);
    SGRAccentPreferencesChanged();
}

static void pickAccentColor(void) {
    SGRPickAccent(@"Accent colour", SGRPickedAccentRGB(),
                  SGRAccentRecentFrom([NSUserDefaults.standardUserDefaults objectForKey:SGRKeyAccentRecent]),
                  ^(NSInteger rgb) { chooseColor(rgb); });
}

static void chooseAccent(void) {
    if (!SGRAccentColor()) {
        pickAccentColor();
        return;
    }
    UIViewController *top = SGTopController();
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Accent colour" message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Pick a colour" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { pickAccentColor(); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Spotify's green" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) { SGSetInt(SGRKeyAccent, -1); SGRAccentPreferencesChanged(); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = top.view;
    sheet.popoverPresentationController.sourceRect = CGRectMake(CGRectGetMidX(top.view.bounds), CGRectGetMidY(top.view.bounds), 0, 0);
    sheet.popoverPresentationController.permittedArrowDirections = 0;
    [top presentViewController:sheet animated:YES completion:nil];
}

// The redesign's rows of the Appearance card (App/Pages.m). AMOLED has no row: the redesign is always black.
NSArray<SGModRow *> *SGRAppearanceRows(void) {
    SGModRow *profile = SGSwitchRow(@"Show profile photo", @"Show the profile photo at the top right",
                                    SGRKeyNavbarProfilePhoto);
    profile.changed = ^(BOOL on) { SGRHomeProfilePhotoPreferenceChanged(); };
    SGModRow *gradient = SGSwitchRow(@"Bottom navbar gradient", @"Show the black fade behind the bottom of the glass tab bar",
                                     SGRKeyNavbarBottomGradient);
    gradient.changed = ^(BOOL on) { SGRSetTabBarGradientVisible(on); };
    return @[
        profile,
        gradient,
        SGWithSymbol(SGStatActionRow(@"Accent colour", nil, ^NSString *{
            NSInteger rgb = SGRPickedAccentRGB();
            return (rgb < 0 || rgb > 0xFFFFFF) ? @"Spotify's green" : [NSString stringWithFormat:@"#%06lX", (long)rgb];
        }, ^{ chooseAccent(); }), @"paintpalette"),
    ];
}
