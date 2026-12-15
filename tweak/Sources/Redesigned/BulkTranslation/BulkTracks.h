#import <Foundation/Foundation.h>

@interface SGRBulkTrack : NSObject
@property (nonatomic, copy) NSString *trackID, *title, *artist, *album;
@property (nonatomic) NSInteger seconds;
- (void)addMetadata:(NSDictionary *)metadata;
@end

@interface SGRBulkTracks : NSObject
@property (nonatomic, readonly) NSURL *nextURL;
@property (nonatomic, readonly) NSArray<SGRBulkTrack *> *tracks;
@property (nonatomic, readonly) NSUInteger pageCount;
- (instancetype)initWithURI:(NSString *)uri;
- (BOOL)consume:(id)response;
@end

NSURL *SGRBulkSpotifyURL(NSString *path);
