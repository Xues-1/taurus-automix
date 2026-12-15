#import <Foundation/Foundation.h>

@interface SGRLibraryTrack : NSObject
@property (nonatomic, copy) NSString *trackID;
@property (nonatomic, copy) NSString *uri;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *artist;
@property (nonatomic, copy) NSString *artistURI;
@property (nonatomic, copy) NSString *album;
@property (nonatomic, copy) NSString *albumURI;
@property (nonatomic, copy) NSString *year;
@property (nonatomic, copy) NSString *artworkURL;
@property (nonatomic) BOOL explicitTrack;
@property (nonatomic) NSTimeInterval addedAt;
@property (nonatomic, copy) NSString *titleFolded;
@property (nonatomic, copy) NSString *artistFolded;
@property (nonatomic, copy) NSString *albumFolded;
@end

extern NSNotificationName const SGRLibrarySongIndexDidUpdateNotification;

@interface SGRLibrarySongIndex : NSObject
+ (instancetype)shared;
- (void)warmAndRefreshIfNeeded;
- (void)searchQuery:(NSString *)query completion:(void (^)(NSArray<SGRLibraryTrack *> *matches))completion;
@end
