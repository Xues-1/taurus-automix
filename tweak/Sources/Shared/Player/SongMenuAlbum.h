#import <Foundation/Foundation.h>

// Owned by one visible sheet. Main thread, including delivery.
@interface SGSongMenuAlbum : NSObject
- (void)load:(NSString *)uri completion:(void (^)(NSString *album))completion;
- (void)cancel;
@end
