#import <UIKit/UIKit.h>

BOOL SGLegacyGlassAvailable(void);

@protocol SGAdaptiveGlass <NSObject>
- (void)setSolidFill:(UIColor *)fill;
@end

@interface SGLegacyGlassView : UIView <SGAdaptiveGlass>
@property (nonatomic) CGFloat cornerRadius;
@property (nonatomic) BOOL capsule;
@property (nonatomic) CGFloat blurRadius; // Regular radius, retained while Clear is active.
@property (nonatomic) BOOL clear;
@property (nonatomic, readonly) UIView *contentView;
@end
