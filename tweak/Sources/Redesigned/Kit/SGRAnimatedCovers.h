#import <UIKit/UIKit.h>
#import <objc/runtime.h>

#define SGRKeyAnimatedCoversEverywhere @"spotifyglass.redesign.animatedCoversEverywhere"
#define SGRExtraCoverPreferencesChanged @"app.retrine.extraCover.preferences"

@interface SGRAnimatedCovers : NSObject
+ (instancetype)shared;
- (BOOL)watch:(UIView *)owner;
- (void)bind:(UIView *)owner parent:(UIView *)parent frame:(CGRect)frame radius:(CGFloat)radius
       album:(NSString *)album occurrence:(id)occurrence bar:(BOOL)bar valid:(BOOL (^)(void))valid;
- (void)forget:(UIView *)owner;
- (void)claim:(id)owner active:(BOOL)active;
- (void)playerWillChange:(UIViewController *)unit opening:(BOOL)opening;
- (void)playerDidChange:(UIViewController *)unit visible:(BOOL)visible;
- (void)changed;
- (void)libraryRow:(UIView *)cell artwork:(UIView *)art;
- (void)trackRow:(UIView *)cell artwork:(UIView *)art track:(NSString *)track valid:(BOOL (^)(void))valid;
- (void)imageChanged:(UIImageView *)image;
- (void)barCard:(UIView *)card shape:(UIView *)shape admission:(BOOL (^)(void))admission;
- (BOOL)hasOtherVideo:(CALayer *)layer;
- (void)barImage:(UIImageView *)image track:(NSString *)track album:(NSString *)album keys:(NSSet *)keys;
- (void)resolved:(NSURL *)file source:(NSString *)source track:(NSString *)track album:(NSString *)album;
@end

static inline SGRAnimatedCovers *SGRExtraCovers(void) {
    return [objc_lookUpClass("SGRAnimatedCovers") shared];
}
