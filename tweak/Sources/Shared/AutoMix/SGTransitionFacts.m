#import "SGTransitionFacts.h"
#import "Shared/Player/PlayerState.h"
#import <objc/message.h>

NSNotificationName const SGAutoMixTransitionDidChangeNotification = @"SGAutoMixTransitionDidChangeNotification";

@interface SGTransitionFacts ()
@property (nonatomic, copy, readwrite) NSString *fromURI;
@property (nonatomic, copy, readwrite, nullable) NSString *fromUID;
@property (nonatomic, copy, readwrite) NSString *toURI;
@property (nonatomic, copy, readwrite, nullable) NSString *toUID;
@property (nonatomic, readwrite) SGTransitionKind kind;
@property (nonatomic, readwrite) BOOL timesKnown;
@property (nonatomic, readwrite) NSTimeInterval outStart;
@property (nonatomic, readwrite) NSTimeInterval outEnd;
@property (nonatomic, readwrite) NSTimeInterval inStart;
@property (nonatomic, readwrite) NSTimeInterval inEnd;
@end

@implementation SGTransitionFacts
@end

static SGTransitionFacts *sg_currentTransition;

static id safeGet(id obj, NSString *name) {
    if (!obj) return nil;
    SEL sel = NSSelectorFromString(name);
    return [obj respondsToSelector:sel] ? ((id (*)(id, SEL))objc_msgSend)(obj, sel) : nil;
}

static NSString *uidOf(id track) {
    id v = safeGet(track, @"UID");
    return [v isKindOfClass:NSString.class] && [v length] ? v : nil;
}

SGTransitionFacts *SGAutoMixCurrentTransition(void) {
    return sg_currentTransition;
}

void SGAutoMixUpdateTransitionFacts(id state, SGTransitionKind kind, BOOL timesKnown,
                                    double outStart, double outEnd, double inStart, double inEnd) {
    if (!state || kind == SGTransitionKindNone) {
        if (sg_currentTransition) {
            sg_currentTransition = nil;
            [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixTransitionDidChangeNotification object:nil];
        }
        return;
    }
    id fromTrack = safeGet(state, @"track");
    id future = safeGet(state, @"future");
    id toTrack = [future isKindOfClass:NSArray.class] ? [(NSArray *)future firstObject] : nil;
    NSString *fromURI = SGURIString(safeGet(fromTrack, @"URI"));
    NSString *toURI = SGURIString(safeGet(toTrack, @"URI"));
    if (!fromURI.length || !toURI.length) {
        if (sg_currentTransition) {
            sg_currentTransition = nil;
            [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixTransitionDidChangeNotification object:nil];
        }
        return;
    }
    NSString *fromUID = uidOf(fromTrack);
    NSString *toUID = uidOf(toTrack);
    if (sg_currentTransition &&
        [sg_currentTransition.fromURI isEqualToString:fromURI] &&
        [sg_currentTransition.toURI isEqualToString:toURI] &&
        (sg_currentTransition.fromUID == fromUID || [sg_currentTransition.fromUID isEqualToString:fromUID]) &&
        (sg_currentTransition.toUID == toUID || [sg_currentTransition.toUID isEqualToString:toUID]) &&
        sg_currentTransition.kind == kind &&
        sg_currentTransition.timesKnown == timesKnown &&
        fabs(sg_currentTransition.outStart - outStart) < 0.05 &&
        fabs(sg_currentTransition.outEnd - outEnd) < 0.05) {
        return;
    }
    SGTransitionFacts *facts = [SGTransitionFacts new];
    facts.fromURI = fromURI;
    facts.fromUID = fromUID;
    facts.toURI = toURI;
    facts.toUID = toUID;
    facts.kind = kind;
    facts.timesKnown = timesKnown;
    facts.outStart = outStart;
    facts.outEnd = outEnd;
    facts.inStart = inStart;
    facts.inEnd = inEnd;
    sg_currentTransition = facts;
    [NSNotificationCenter.defaultCenter postNotificationName:SGAutoMixTransitionDidChangeNotification object:nil];
}
