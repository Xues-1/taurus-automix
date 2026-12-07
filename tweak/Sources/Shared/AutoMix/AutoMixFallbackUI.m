#import "AutoMixFallbackUI.h"
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import <UIKit/UIKit.h>

void SGAutoMixPresentFallbackPrompt(SGAutoMixEngineResult *result, void (^onSwitchToCrossfade)(void)) {
    if (!result) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        UIViewController *top = SGTopController();
        if (!top || top.presentedViewController) return;

        NSString *title = @"AutoMix Unavailable Here";
        NSString *msg = (result.status == SGAutoMixPreflightInsufficientTracks)
            ? @"Fewer than 3 upcoming songs are queued, so Smart AutoMix can't build a smooth harmonic sequence."
            : @"These songs have very different tempos or keys (<35% harmonic match). Switch to smooth Crossfade instead?";

        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                       message:msg
                                                                preferredStyle:UIAlertControllerStyleAlert];
        alert.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        [alert addAction:[UIAlertAction actionWithTitle:@"Use Crossfade"
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            if (onSwitchToCrossfade) onSwitchToCrossfade();
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:@"Keep AutoMix"
                                                  style:UIAlertActionStyleCancel
                                                handler:nil]];
        [top presentViewController:alert animated:YES completion:nil];
    });
}
