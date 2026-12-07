#import <UIKit/UIKit.h>

FOUNDATION_EXPORT NSNotificationName const SGArtistLogosDidChangeNotification; // object: artist URI, nil for Remove All

typedef NS_ENUM(NSInteger, SGArtistLogoTint) {
    SGArtistLogoTintOriginal, SGArtistLogoTintWhite, SGArtistLogoTintAccent
};
typedef struct {
    BOOL trim;
    CGFloat scale, offsetY;
    SGArtistLogoTint tint;
    BOOL removeBackground;
} SGArtistLogoAdjustments;

// A snapshot and edit token. A nil token with an error is NOT Automatic.
@interface SGArtistLogoEdit : NSObject
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
+ (instancetype)beginForArtist:(NSString *)artistURI error:(NSError **)error;
@property (nonatomic, readonly, copy) NSString *artistURI, *revisionID; // nil revision: Automatic
@property (nonatomic, readonly) CGRect trimRect;
@property (nonatomic, readonly) SGArtistLogoAdjustments adjustments;
@property (nonatomic, readonly, getter=isSuperseded) BOOL superseded;
// Capture the token before requesting the file. Keep the source stable until done (main queue).
- (void)importFile:(NSURL *)file progress:(NSProgress *)progress done:(void (^)(NSError *error))done;
- (void)importFile:(NSURL *)file adjustments:(SGArtistLogoAdjustments)adjustments progress:(NSProgress *)progress done:(void (^)(NSError *error))done;
- (BOOL)saveAdjustments:(SGArtistLogoAdjustments)adjustments error:(NSError **)error;
- (BOOL)remove:(NSError **)error;
@end

// On main: independent pixels, nil/nil for Automatic, or nil/error (including stale).
void SGArtistLogoRead(SGArtistLogoEdit *edit, void (^done)(UIImage *image, NSError *error));
void SGArtistLogoReadOriginal(SGArtistLogoEdit *edit, void (^done)(UIImage *image, CGRect ink, NSError *error));
uint64_t SGArtistLogoChoiceGeneration(NSError **error);
typedef NS_ENUM(NSInteger, SGArtistLogoClearResult) {
    SGArtistLogoClearNotCommitted, SGArtistLogoClearComplete, SGArtistLogoClearCleanupIncomplete
};
SGArtistLogoClearResult SGArtistLogosRemoveAll(NSError **error);
// Count of committed choices and bytes of regular stored masters.
// On failure, outputs are untouched. May perform filesystem I/O.
BOOL SGArtistLogosUsage(NSUInteger *count, uint64_t *bytes, NSError **error);
