// Serial queue/playlist Soulseek lossless downloader for Tier 2 Dual-Deck readiness.
// Main thread only.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface SLBatchDownloader : NSObject
+ (instancetype)shared;
@property (nonatomic, readonly) BOOL isRunning;
@property (nonatomic, readonly, copy, nullable) NSString *progressSummary;
/// Each dictionary may contain: title (required), artist, album, uri (required, spotify:track:...), duration (NSNumber).
- (void)startWithTracks:(NSArray<NSDictionary *> *)tracks;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
