#import "Redesigned/Kit/SGRHeaderInfo.h"

typedef void (^SGRLogoChoose)(NSString *uri, NSString *name, SGArtistLogoEdit *edit, BOOL (^current)(void));
@interface SGRArtistLogoBinding : NSObject
- (instancetype)initWithInfo:(SGRHeaderInfo *)info current:(BOOL (^)(NSString *uri, NSString *name))current
                      choose:(SGRLogoChoose)choose;
- (BOOL)ownsInfo:(SGRHeaderInfo *)info;
- (void)detach;
- (void)retire;
- (void)bindURI:(NSString *)uri name:(NSString *)name;
@end

void SGRChooseArtistLogo(UIView *anchor, SGArtistLogoEdit *edit, NSString *name, UIColor *field, BOOL (^current)(void));
