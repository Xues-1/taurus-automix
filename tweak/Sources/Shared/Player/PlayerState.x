// PlayerState.h names the hooks and why they are the ones.
#import "Core/SGCore.h"
#import "PlayerState.h"
#import <objc/message.h>

NSString *SGURIString(id uri) {
    if ([uri isKindOfClass:NSString.class]) return uri;
    if ([uri isKindOfClass:NSURL.class]) return ((NSURL *)uri).absoluteString;
    return nil;
}

static NSHashTable<id<SGPlayerStateObserver>> *sg_stateObservers;
static NSHashTable *sg_activePlayers;
static __weak id sg_activePlayer;
static SPTPlayerState *sg_playerState;
static NSString *sg_stateKey;
// Set once the now playing platform has reported; the mod's own observer on the player stands down.
static BOOL sg_platformReported = NO;

void SGRegisterActivePlayer(id player) {
    if (!player || player == sg_activePlayer) return;
    id target = player;
    Class esperanto = objc_getClass("SPTEsperantoPlayer");
    if (esperanto && ![target isKindOfClass:esperanto]) {
        if ([target respondsToSelector:@selector(player)]) {
            id inner = ((id (*)(id, SEL))objc_msgSend)(target, @selector(player));
            if (inner) target = inner;
        }
    }
    if (![target respondsToSelector:@selector(pause:)] && ![target respondsToSelector:@selector(resume:)]) return;
    if (!sg_activePlayers) sg_activePlayers = [NSHashTable weakObjectsHashTable];
    [sg_activePlayers addObject:target];
    sg_activePlayer = target;
}

id<SPTPlayer> SGActivePlayer(void) {
    NSString *currentURI = SGURIString(sg_playerState.track.URI);
    id fallback = sg_activePlayer;
    for (id candidate in sg_activePlayers.allObjects) {
        if (!candidate) continue;
        if (!fallback) fallback = candidate;
        if (currentURI.length && [candidate respondsToSelector:@selector(state)]) {
            SPTPlayerState *st = ((id (*)(id, SEL))objc_msgSend)(candidate, @selector(state));
            if ([SGURIString(st.track.URI) isEqualToString:currentURI]) {
                sg_activePlayer = candidate;
                return candidate;
            }
        }
    }
    return fallback;
}

void SGAddPlayerStateObserver(id<SGPlayerStateObserver> observer) {
    if (!observer) return;
    if (!sg_stateObservers) sg_stateObservers = [NSHashTable weakObjectsHashTable];
    [sg_stateObservers addObject:observer];
}

SPTPlayerState *SGPlayerState(void) {
    return sg_playerState;
}

// What an observer is told about; the state object itself is new with every position report.
static NSString *keyOf(SPTPlayerState *state) {
    SPTPlayerOptions *options = [state respondsToSelector:@selector(options)] ? state.options : nil;
    BOOL shuffling = [options respondsToSelector:@selector(shufflingContext)] && options.shufflingContext;
    NSDictionary *metadata = [state.track.metadata isKindOfClass:NSDictionary.class] ? state.track.metadata : nil;
    NSString *canvas = [metadata[@"canvas.url"] isKindOfClass:NSString.class] ? metadata[@"canvas.url"] : @"";
    NSString *kind = [metadata[@"canvas.type"] isKindOfClass:NSString.class] ? metadata[@"canvas.type"] : @"";
    id future = [state respondsToSelector:@selector(future)] ? state.future : nil;
    id nextTrack = [future isKindOfClass:NSArray.class] ? [(NSArray *)future firstObject] : nil;
    NSString *nextURI = [nextTrack respondsToSelector:@selector(URI)] ? (SGURIString([nextTrack URI]) ?: @"") : @"";
    SEL revSel = NSSelectorFromString(@"queueRevision");
    id revObj = [state respondsToSelector:revSel] ? ((id (*)(id, SEL))objc_msgSend)(state, revSel) : nil;
    NSString *rev = [revObj isKindOfClass:NSString.class] ? revObj : @"";
    return [NSString stringWithFormat:@"%@|%@|%d%d%d%d|%@|%@|%@|%@", SGURIString(state.track.URI), SGURIString(state.contextURI),
            state.isPaused, state.isPlaying, [state respondsToSelector:@selector(isLoading)] && state.isLoading, shuffling,
            canvas, kind, nextURI, rev];
}

static void publish(SPTPlayerState *state) {
    sg_playerState = state;
    NSString *key = keyOf(state);
    if ([key isEqualToString:sg_stateKey]) return;
    sg_stateKey = key;
    for (id<SGPlayerStateObserver> observer in sg_stateObservers.allObjects) [observer playerStateDidChange:state];
}

static void report(id state, BOOL platform) {
    if (![state isKindOfClass:objc_getClass("SPTPlayerState")]) return;
    dispatch_block_t apply = ^{
        if (platform) sg_platformReported = YES;
        else if (sg_platformReported) return;
        publish(state);
    };
    if (NSThread.isMainThread) apply();
    else dispatch_async(dispatch_get_main_queue(), apply);
}

@interface SGPlayerObserver : NSObject
@end

@implementation SGPlayerObserver
- (void)player:(id)player stateDidChange:(id)state {
    report(state, NO);
}
@end

static SGPlayerObserver *sg_ownObserver;

%hook _TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation
- (void)player:(id)player stateDidChange:(id)state {
    %orig;
    SGRegisterActivePlayer(player);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        SGLog(@"player state: from %@, a %@, on the main thread %d", [player class], [state class], NSThread.isMainThread);
    });
    report(state, YES);
}
%end

%hook SPTEsperantoPlayer
- (void)addPlayerObserver:(id)observer {
    %orig;
    SGRegisterActivePlayer(self);
    id player = self;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            sg_ownObserver = [SGPlayerObserver new];
            [(id<SPTPlayer>)player addPlayerObserver:sg_ownObserver];
            id state = [player respondsToSelector:@selector(state)] ? [(id<SPTPlayer>)player state] : nil;
            if (state) report(state, NO);
        });
    });
}
%end

%ctor {
    %init;
    SGRequireClasses(@[@"_TtC23NowPlaying_PlatformImpl28StatefulPlayerImplementation", @"SPTEsperantoPlayer", @"SPTPlayerState"]);
}
