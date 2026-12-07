@interface SGDJSegmentSkip : NSObject
@property NSUInteger generation;
@property NSString *page, *interaction;
@property SPTPlayerTrack *anchor;
@property BOOL remote, wasPaused, sentAnchor, sentNext, sentFallback;
@property SPTPlayerTrack *at;
@property uint64_t mute;
@property NSTimer *timer, *stall;
@end
@implementation SGDJSegmentSkip
@end
static SGDJSegmentSkip *sSkip;
static void finishSegment(SGDJSegmentSkip *skip, BOOL restore) {
    if (!skip || skip != sSkip) return;
    sSkip = nil;
    [skip.timer invalidate];
    [skip.stall invalidate];
    if (skip.mute) SGPlayerEndDJMute(skip.mute);
    SGDJQueueFinishPick(skip.generation);
    if (restore && skip.wasPaused && !SGPlayerState().isPaused) {
        sInternalDJPause = YES;
        @try { [(id<SPTPlayer>)sessionPlayer pause:nil]; } @finally { sInternalDJPause = NO; }
    } else if (restore && !skip.remote && !skip.wasPaused && SGPlayerState().isPaused) [(id<SPTPlayer>)sessionPlayer resume:nil];
}
static void cancelDJTransition(void) {
    abandonIntent(NO);
    finishSegment(sSkip,NO);
    SGDJPickCancel();
}
static void driveSegment(SPTPlayerState *state) {
    SGDJSegmentSkip *skip = sSkip;
    if (!skip || prefixHasPriority()) return;
    if (!skip.sentAnchor) {
        if (!skip.remote && !state.isPaused) return;
        skip.sentAnchor = YES;
        if (skip.anchor && !sameTrack(skip.anchor,state.track)) { skipForward(skip.anchor); return; }
    }
    if (!skip.at && skip.anchor && !sameTrack(skip.anchor,state.track)) return;
    if (!sameTrack(skip.at,state.track)) {
        [skip.stall invalidate]; skip.stall = nil; skip.sentNext = skip.sentFallback = NO; skip.at = state.track;
    }
    if (skip.sentNext) return;
    SPTPlayerTrack *next = nil;
    for (SPTPlayerTrack *t in state.future) {
        if ([SGURIString(t.URI) isEqual:@"spotify:delimiter"]) break;
        if (isCoreQueued(t)) return;
        NSString *p = t.metadata[@"page_instance_id"], *i = t.metadata[@"interaction_id"];
        if ((p && skip.page && ![p isEqual:skip.page]) || (i && skip.interaction && ![i isEqual:skip.interaction])) { next = t; break; }
    }
    if (next) {
        [skip.stall invalidate]; skip.stall = nil; skip.sentNext = YES; skipForward(next);
    } else if (!skip.stall && !skip.sentFallback) {
        skip.stall = [NSTimer timerWithTimeInterval:kIdentitySeconds repeats:NO block:^(NSTimer *timer) {
            if (sSkip != skip || skip.stall != timer) return;
            skip.stall = nil;
            if (prefixHasPriority() || !sameTrack(skip.at,SGPlayerState().track)) return;
            skip.sentFallback = YES; skipForward(nil);
        }];
        [NSRunLoop.mainRunLoop addTimer:skip.stall forMode:NSRunLoopCommonModes];
    }
}
static void skipToNextDJSegment(void) {
    if (!sDJActive || !sSetDeterminate || sPickingSegment) return;
    if (prefixHasPriority()) {
        [SGAlbumQueueNotice showIn:sQueuePageView.window title:SGL(@"dj.unavailable", @"Next DJ Set unavailable")
            detail:SGL(@"dj.queued_first", @"Play your queued tracks before changing DJ sets.") symbol:@"text.line.first.and.arrowtriangle.forward"];
        return;
    }
    BOOL remote = SGPlayerPlaybackIsRemote();
    if (!remote && !canMuteDJLocally()) {
        [SGAlbumQueueNotice showIn:sQueuePageView.window title:SGL(@"dj.unavailable", @"Next DJ Set unavailable")
            detail:SGL(@"dj.local_wait", @"Local playback isn't ready for the transition yet.") symbol:@"exclamationmark.circle"];
        return;
    }
    SPTPlayerState *state = SGPlayerState();
    SGDJSegmentSkip *skip = [SGDJSegmentSkip new];
    skip.generation = SGDJQueueBeginPick();
    if (!skip.generation) return;
    skip.remote = remote; skip.wasPaused = state.isPaused;
    skip.page = state.track.metadata[@"page_instance_id"]; skip.interaction = state.track.metadata[@"interaction_id"];
    for (SPTPlayerTrack *t in state.future) {
        if ([SGURIString(t.URI) isEqual:@"spotify:delimiter"] || (skip.page && t.metadata[@"page_instance_id"] &&
            ![t.metadata[@"page_instance_id"] isEqual:skip.page])) break;
        if (isDJTrack(t)) skip.anchor = t;
    }
    sSkip = skip;
    if (!remote) skip.mute = SGPlayerArmDJMute(22);
    __weak SGDJSegmentSkip *weak = skip;
    skip.timer = [NSTimer timerWithTimeInterval:22 repeats:NO block:^(NSTimer *timer) {
        if (!weak || weak != sSkip) return;
        finishSegment(weak,YES);
        [SGAlbumQueueNotice showIn:sQueuePageView.window title:SGL(@"dj.change_failed", @"Couldn't change DJ set")
            detail:SGL(@"dj.load_failed", @"DJ didn't load another segment. Try again.") symbol:@"exclamationmark.circle"];
    }];
    [NSRunLoop.mainRunLoop addTimer:skip.timer forMode:NSRunLoopCommonModes];
    if (!remote && !state.isPaused) {
        sInternalDJPause = YES;
        @try { [(id<SPTPlayer>)sessionPlayer pause:nil]; } @finally { sInternalDJPause = NO; }
    }
    if (sSkip == skip && state == SGPlayerState()) driveSegment(state);
}
