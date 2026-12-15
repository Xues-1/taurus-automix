#import "SGMotionTicket.h"

dispatch_queue_t SGMotionStoreQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("retrine.motion.store", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

@implementation SGMotionTicket
- (void)cancel {
    if (_cancelled) return;
    _cancelled = YES;
    [_child cancel];
    _child = nil;
    dispatch_block_t cancel = _onCancel;
    _onCancel = nil;
    if (cancel) cancel();
}
@end
