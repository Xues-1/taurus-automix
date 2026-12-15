#import "AnimatedArtwork.h"

dispatch_queue_t SGMotionStoreQueue(void);

// Internal request-chain ownership; all access is on main.
@interface SGMotionTicket ()
@property (nonatomic) BOOL selectedCover;
@property (nonatomic, readonly) BOOL cancelled;
@property (nonatomic, strong) SGMotionTicket *child;
@property (nonatomic, copy) dispatch_block_t onCancel;
@end
