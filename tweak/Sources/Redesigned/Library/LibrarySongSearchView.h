#import <UIKit/UIKit.h>

@class SGRLibraryTrack;

@interface SGRLibrarySongResultsView : UIView
@property (nonatomic, copy) void (^onSelectTrack)(SGRLibraryTrack *track);
@property (nonatomic, copy) void (^onSeeAll)(NSArray<SGRLibraryTrack *> *matches, NSString *query);
- (void)updateWithMatches:(NSArray<SGRLibraryTrack *> *)matches query:(NSString *)query;
- (CGFloat)preferredHeightForWidth:(CGFloat)width;
@end

@interface SGRLibrarySongSearchAllController : UITableViewController
- (instancetype)initWithMatches:(NSArray<SGRLibraryTrack *> *)matches query:(NSString *)query;
@end
