#import "Core/SGCore.h"
#import "DJPick.h"
#import "DJQueue.h"
#import "Shared/AdBlock/Protobuf.h"
#import <objc/message.h>

@interface SGDJPickWait : NSObject
@property NSUInteger generation;
@property BOOL dispatched;
@property NSMutableArray *acknowledgements;
@property NSTimer *timer;
@end
@implementation SGDJPickWait
@end
static SGDJPickWait *sPickWait;
static NSError *pickError(NSString *message) {
    return [NSError errorWithDomain:@"dev.retrine.dj-pick" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];
}
static void endPickWait(SGDJPickWait *wait) {
    if (!wait || sPickWait != wait) return;
    [wait.timer invalidate];
    sPickWait = nil;
    SGDJQueueFinishPick(wait.generation);
}
void SGDJPickCancel(void) { endPickWait(sPickWait); }
void SGDJPickRequest(id player, void (^completion)(NSError *error)) {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ SGDJPickRequest(player,completion); });
        return;
    }
    if (sPickWait) {
        if (completion && sPickWait.dispatched) completion(nil);
        else if (completion) [sPickWait.acknowledgements addObject:[completion copy]];
        return;
    }
    SEL send = NSSelectorFromString(@"signal:parameters:options:loggingParams:"), signals = NSSelectorFromString(@"signals");
    SPTPlayerState *state = SGPlayerState();
    id supported = [state respondsToSelector:signals] ? ((id (*)(id,SEL))objc_msgSend)(state,signals) : nil;
    NSUInteger generation = player == SGPublishedPlayer() && SGIsDJSession(state) && [player respondsToSelector:send] &&
        [supported containsObject:@"prompt"] ? SGDJQueueBeginPick() : 0;
    if (!generation) {
        if (completion) completion(pickError(SGL(@"dj.not_ready", @"DJ isn't ready to accept a request right now.")));
        return;
    }
    SGDJPickWait *wait = [SGDJPickWait new];
    wait.generation = generation;
    wait.acknowledgements = [NSMutableArray array];
    if (completion) [wait.acknowledgements addObject:[completion copy]];
    sPickWait = wait;
    NSError *error = nil;
    @try {
        NSData *payload = SGPBSerialize(@[SGPBString(1,@"Surprise me with a new mix based on my taste."),SGPBVarint(2,3)]);
        ((id (*)(id,SEL,id,id,id,id))objc_msgSend)(player,send,@"prompt",[payload base64EncodedStringWithOptions:0],nil,nil);
    } @catch (NSException *exception) {
        error = pickError(SGL(@"dj.send_failed", @"DJ couldn't send the request. Try again."));
    }
    if (error) endPickWait(wait);
    else if (sPickWait == wait) {
        wait.dispatched = YES;
        __weak SGDJPickWait *weak = wait;
        wait.timer = [NSTimer timerWithTimeInterval:20 repeats:NO block:^(NSTimer *timer) { endPickWait(weak); }];
        [NSRunLoop.mainRunLoop addTimer:wait.timer forMode:NSRunLoopCommonModes];
    }
    for (void (^ack)(NSError *) in wait.acknowledgements) ack(error);
    [wait.acknowledgements removeAllObjects];
}
