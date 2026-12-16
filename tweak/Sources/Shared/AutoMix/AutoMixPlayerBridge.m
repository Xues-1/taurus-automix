#import "AutoMixPlayerBridge.h"
#import "Core/SGLog.h"
#import "Shared/Player/PlayerState.h"
#import <objc/message.h>

static NSHashTable *sg_players(void) {
    static NSHashTable *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = [NSHashTable weakObjectsHashTable];
    });
    return table;
}

static __weak id sg_recentPlayer;

static id safeGet(id obj, NSString *name) {
    if (!obj) return nil;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(obj, sel);
}

static void safeSet(id obj, NSString *name, id value) {
    if (!obj) return;
    SEL sel = NSSelectorFromString(name);
    if (![obj respondsToSelector:sel]) return;
    ((void (*)(id, SEL, id))objc_msgSend)(obj, sel, value);
}

void SGAutoMixPlayerBridgeRegisterPlayer(id player) {
    if (!player || player == sg_recentPlayer) return;
    dispatch_block_t work = ^{
        id target = player;
        if (target == sg_recentPlayer) return;
        Class esperanto = NSClassFromString(@"SPTEsperantoPlayer");
        if (esperanto && ![target isKindOfClass:esperanto]) {
            id inner = safeGet(target, @"player");
            if (inner && [inner isKindOfClass:esperanto]) {
                target = inner;
            } else if (![target respondsToSelector:NSSelectorFromString(@"seekTo:")] &&
                       ![target respondsToSelector:NSSelectorFromString(@"setQueue:")]) {
                return;
            }
        }
        [sg_players() addObject:target];
        sg_recentPlayer = target;
    };
    if (NSThread.isMainThread) work();
    else dispatch_async(dispatch_get_main_queue(), work);
}

id SGAutoMixPlayerBridgeActivePlayer(void) {
    id state = SGPlayerState();
    NSString *currentURI = SGURIString(safeGet(safeGet(state, @"track"), @"URI"));
    id fallback = sg_recentPlayer;
    for (id candidate in sg_players().allObjects) {
        if (!candidate) continue;
        if (!fallback) fallback = candidate;
        id cState = safeGet(candidate, @"state");
        NSString *cURI = SGURIString(safeGet(safeGet(cState, @"track"), @"URI"));
        if (currentURI.length && [cURI isEqualToString:currentURI]) {
            sg_recentPlayer = candidate;
            return candidate;
        }
        if ([candidate respondsToSelector:NSSelectorFromString(@"setQueue:")] ||
            [candidate respondsToSelector:NSSelectorFromString(@"seekTo:")]) {
            fallback = candidate;
        }
    }
    return fallback;
}

void SGAutoMixPlayerBridgeFetchQueue(void (^completion)(id currentTrack, NSArray *futureTracks, id queueObject, NSString *revision)) {
    if (!completion) return;
    dispatch_block_t run = ^{
        id player = SGAutoMixPlayerBridgeActivePlayer();
        id state = SGPlayerState() ?: safeGet(player, @"state");
        id currentTrack = safeGet(state, @"track");
        id stateFuture = safeGet(state, @"future");
        NSArray *fallbackFuture = [stateFuture isKindOfClass:NSArray.class] ? stateFuture : @[];

        SEL getQueueSel = NSSelectorFromString(@"getQueueWithCallback:");
        if (!player || ![player respondsToSelector:getQueueSel]) {
            completion(currentTrack, fallbackFuture, nil, nil);
            return;
        }

        __block BOOL finished = NO;
        void (^finish)(id, NSArray *, id, NSString *) = ^(id track, NSArray *future, id qObj, NSString *rev) {
            dispatch_block_t deliver = ^{
                if (finished) return;
                finished = YES;
                completion(track ?: currentTrack, future.count ? future : fallbackFuture, qObj, rev);
            };
            if (NSThread.isMainThread) deliver();
            else dispatch_async(dispatch_get_main_queue(), deliver);
        };

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            finish(currentTrack, fallbackFuture, nil, nil);
        });

        @try {
            void (^cb)(id) = ^(id queueObj) {
                id qTrack = safeGet(queueObj, @"track") ?: currentTrack;
                id nextTracks = safeGet(queueObj, @"nextTracks");
                if (![nextTracks isKindOfClass:NSArray.class]) {
                    nextTracks = safeGet(queueObj, @"tracks");
                }
                NSArray *future = [nextTracks isKindOfClass:NSArray.class] ? nextTracks : fallbackFuture;
                id revObj = safeGet(queueObj, @"revision");
                NSString *rev = [revObj isKindOfClass:NSString.class] ? revObj : nil;
                finish(qTrack, future, queueObj, rev);
            };
            (void)((id (*)(id, SEL, id))objc_msgSend)(player, getQueueSel, cb);
        } @catch (NSException *exception) {
            SGLog(@"automix: fetchQueue failed: %@", exception.reason);
            finish(currentTrack, fallbackFuture, nil, nil);
        }
    };
    if (NSThread.isMainThread) run();
    else dispatch_async(dispatch_get_main_queue(), run);
}

void SGAutoMixPlayerBridgeApplyQueue(NSArray *reorderedFutureTracks, id queueObject, NSString *revision,
                                     void (^completion)(BOOL applied, NSString *reason)) {
    void (^done)(BOOL, NSString *) = ^(BOOL ok, NSString *reason) {
        if (!completion) return;
        if (NSThread.isMainThread) completion(ok, reason);
        else dispatch_async(dispatch_get_main_queue(), ^{ completion(ok, reason); });
    };

    dispatch_block_t run = ^{
        id player = SGAutoMixPlayerBridgeActivePlayer();
        if (!player) {
            done(NO, @"Spotify player not connected");
            return;
        }
        if (![reorderedFutureTracks isKindOfClass:NSArray.class] || reorderedFutureTracks.count == 0) {
            done(NO, @"No tracks to reorder");
            return;
        }

        if (!queueObject || ![queueObject conformsToProtocol:@protocol(NSCopying)] || !revision.length) {
            done(NO, @"No live queue revision");
            return;
        }

        id mutableQueue = nil;
        @try { mutableQueue = [queueObject copy]; } @catch (NSException *e) { mutableQueue = nil; }
        if (!mutableQueue || ![mutableQueue respondsToSelector:NSSelectorFromString(@"setNextTracks:")]) {
            done(NO, @"Queue object unavailable");
            return;
        }

        @try {
            safeSet(mutableQueue, @"setNextTracks:", reorderedFutureTracks);

            SEL sel1 = NSSelectorFromString(@"setQueue:");
            SEL sel2 = NSSelectorFromString(@"setQueue:options:");
            SEL sel3 = NSSelectorFromString(@"setQueue:options:loggingParams:");
            id task = nil;
            if ([player respondsToSelector:sel1]) {
                task = ((id (*)(id, SEL, id))objc_msgSend)(player, sel1, mutableQueue);
            } else if ([player respondsToSelector:sel2]) {
                task = ((id (*)(id, SEL, id, id))objc_msgSend)(player, sel2, mutableQueue, nil);
            } else if ([player respondsToSelector:sel3]) {
                task = ((id (*)(id, SEL, id, id, id))objc_msgSend)(player, sel3, mutableQueue, nil, nil);
            } else {
                done(NO, @"Player does not expose setQueue");
                return;
            }

            SEL addCb = NSSelectorFromString(@"addCallback:on:");
            SEL addErr = NSSelectorFromString(@"addErrorCallback:on:");
            if (task && [task respondsToSelector:addCb] && [task respondsToSelector:addErr]) {
                __block BOOL settled = NO;
                void (^settle)(BOOL, NSString *) = ^(BOOL ok, NSString *msg) {
                    dispatch_block_t fire = ^{
                        if (settled) return;
                        settled = YES;
                        done(ok, msg);
                    };
                    if (NSThread.isMainThread) fire();
                    else dispatch_async(dispatch_get_main_queue(), fire);
                };
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    settle(YES, @"Active queue reordered");
                });
                void (^onOK)(id) = ^(id res) {
                    settle(YES, @"Active queue reordered");
                };
                void (^onErr)(NSError *) = ^(NSError *err) {
                    NSString *msg = err.localizedDescription ?: @"setQueue rejected";
                    SGLog(@"automix: setQueue SPTask error: %@", msg);
                    settle(NO, msg);
                };
                ((id (*)(id, SEL, id, id))objc_msgSend)(task, addCb, onOK, dispatch_get_main_queue());
                ((id (*)(id, SEL, id, id))objc_msgSend)(task, addErr, onErr, dispatch_get_main_queue());
            } else {
                done(YES, @"Active queue reordered");
            }
        } @catch (NSException *exception) {
            SGLog(@"automix: applyQueue failed: %@", exception.reason);
            done(NO, exception.reason ?: @"setQueue exception");
        }
    };

    if (NSThread.isMainThread) run();
    else dispatch_async(dispatch_get_main_queue(), run);
}

void SGAutoMixPlayerBridgeSkipAndSeek(double targetSeconds, void (^completion)(BOOL ok)) {
    void (^done)(BOOL) = ^(BOOL ok) {
        if (!completion) return;
        if (NSThread.isMainThread) completion(ok);
        else dispatch_async(dispatch_get_main_queue(), ^{ completion(ok); });
    };

    dispatch_block_t run = ^{
        id player = SGAutoMixPlayerBridgeActivePlayer();
        if (!player) {
            done(NO);
            return;
        }
        SEL skipSel = NSSelectorFromString(@"skipToNextTrack");
        SEL skipOptsSel = NSSelectorFromString(@"skipToNextTrackWithOptions:");
        BOOL skipped = NO;
        @try {
            if ([player respondsToSelector:skipSel]) {
                ((void (*)(id, SEL))objc_msgSend)(player, skipSel);
                skipped = YES;
            } else if ([player respondsToSelector:skipOptsSel]) {
                ((id (*)(id, SEL, id))objc_msgSend)(player, skipOptsSel, nil);
                skipped = YES;
            }
        } @catch (NSException *exception) {
            SGLog(@"automix: skipToNextTrack failed: %@", exception.reason);
        }
        if (!skipped) {
            done(NO);
            return;
        }
        if (targetSeconds > 0.05) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(80 * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
                id active = SGAutoMixPlayerBridgeActivePlayer() ?: player;
                SEL seekSel = NSSelectorFromString(@"seekTo:");
                if ([active respondsToSelector:seekSel]) {
                    @try {
                        ((id (*)(id, SEL, double))objc_msgSend)(active, seekSel, targetSeconds);
                    } @catch (NSException *exception) {
                        SGLog(@"automix: seekTo after skip failed: %@", exception.reason);
                    }
                }
                done(YES);
            });
        } else {
            done(YES);
        }
    };

    if (NSThread.isMainThread) run();
    else dispatch_async(dispatch_get_main_queue(), run);
}

@implementation SGAutoMixPlayerBridge
@end
