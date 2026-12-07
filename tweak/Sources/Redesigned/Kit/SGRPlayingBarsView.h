#import <UIKit/UIKit.h>

#define SGRKeyPlayingBars @"spotifyglass.redesign.playingBars"
#define SGRPlayingBarsDidChangeNotification @"SGRPlayingBarsDidChange"

@interface SGRPlayingBarsView : UIView
@end

typedef NS_ENUM(NSUInteger, SGRBarsSurface) { SGRBarsQueue, SGRBarsPlaylist, SGRBarsArtist, SGRBarsAlbum };
void SGRWatchBarsRow(UIView *cell, SGRBarsSurface surface);
void SGRForgetBarsRow(UIView *cell, SGRBarsSurface surface);
void SGRBarsRowMoved(UIView *cell);
void SGRObserveIndicator(UIView *cell, UIView *wrapper, UIView *row, UIView *leading, UICollectionView *rankedList, NSString *rankedURI);
BOOL SGRHasMountedBars(UIView *cell);
void SGRWithdrawBars(UIView *cell);
void SGRApplyOrdinalAlpha(UIView *cell, UILabel *number, CGFloat alpha);
BOOL SGRPlayingBarsEnabled(void);
void SGRPlayingBarsVisibilityChanged(void);
BOOL SGRVisibleThroughRow(UIView *view, UIView *row);
void SGRArtworkBars(UIView *cell, UIView *row, UIView *art, UIView *wrapper);
void SGRMountBars(UIView *cell, UIView *parent, CGRect frame, CGFloat radius, CALayerCornerCurve curve,
                  BOOL inlineStyle, UIView *wrapper, UIView *ordinal);
extern const CGFloat SGRInlineBarsWidth;
