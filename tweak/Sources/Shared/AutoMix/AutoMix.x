#import "Core/SGCore.h"
#import "AutoMix.h"
#import "AutoMixEchoOutDSP.h"
#import "AutoMixPlayerBridge.h"
#import "Shared/Player/PlayerState.h"
#import <objc/runtime.h>
#include <stdlib.h>
#include <string.h>

static BOOL sg_methodMatches(Method method, const char *retPrefix, NSArray<NSString *> *argPrefixes) {
    if (!method) return NO;
    char *retType = method_copyReturnType(method);
    BOOL retOK = retType && strncmp(retType, retPrefix, strlen(retPrefix)) == 0;
    free(retType);
    if (!retOK) return NO;
    unsigned int totalArgs = method_getNumberOfArguments(method);
    if (totalArgs != 2 + argPrefixes.count) return NO;
    for (NSUInteger i = 0; i < argPrefixes.count; i++) {
        char *argType = method_copyArgumentType(method, (unsigned int)(i + 2));
        const char *expected = argPrefixes[i].UTF8String;
        BOOL argOK = argType && strncmp(argType, expected, strlen(expected)) == 0;
        free(argType);
        if (!argOK) return NO;
    }
    return YES;
}

BOOL SGAutoMixRuntimeABISupported(void) {
    Class prefsCls = NSClassFromString(@"_TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation");
    Class espPlayer = NSClassFromString(@"SPTEsperantoPlayer");
    Class espClient = NSClassFromString(@"ESPContextPlayerClientImpl");
    Class remoteCfg = NSClassFromString(@"SPTRemoteConfigCoreImpl");
    if (!prefsCls || !espPlayer || !espClient || !remoteCfg) return NO;
    if (!sg_methodMatches(class_getInstanceMethod(prefsCls, @selector(audioAutomix)), "B", @[]) &&
        !sg_methodMatches(class_getInstanceMethod(prefsCls, @selector(audioAutomix)), "c", @[])) return NO;
    if (!sg_methodMatches(class_getInstanceMethod(prefsCls, @selector(setAudioAutomix:)), "v", @[@"B"]) &&
        !sg_methodMatches(class_getInstanceMethod(prefsCls, @selector(setAudioAutomix:)), "v", @[@"c"])) return NO;
    if (!sg_methodMatches(class_getInstanceMethod(prefsCls, @selector(audioCrossfade)), "B", @[]) &&
        !sg_methodMatches(class_getInstanceMethod(prefsCls, @selector(audioCrossfade)), "c", @[])) return NO;
    if (!sg_methodMatches(class_getInstanceMethod(prefsCls, @selector(audioCrossfadeTime)), "q", @[]) &&
        !sg_methodMatches(class_getInstanceMethod(prefsCls, @selector(audioCrossfadeTime)), "i", @[])) return NO;
    if (!sg_methodMatches(class_getInstanceMethod(espClient, @selector(play:onResponse:)), "@", @[@"@", @"@"]) &&
        !sg_methodMatches(class_getInstanceMethod(espClient, @selector(play:onResponse:)), "v", @[@"@", @"@"])) return NO;
    return YES;
}

@interface SGAutoMixWatch : NSObject <SGPlayerStateObserver>
@end
@implementation SGAutoMixWatch
- (void)playerStateDidChange:(SPTPlayerState *)state {
    SGAutoMixPlayerStateChanged(state);
}
@end

%hook SPTEsperantoPlayer
- (id)state {
    SGAutoMixPlayerBridgeRegisterPlayer(self);
    return %orig;
}
- (void)addPlayerObserver:(id)observer {
    %orig;
    SGAutoMixPlayerAvailable(self);
    SGAutoMixPlayerBridgeRegisterPlayer(self);
}
- (id)playContext:(id)context options:(id)options {
    SGAutoMixPlayerAvailable(self);
    SGAutoMixPlayerBridgeRegisterPlayer(self);
    return %orig(SGAutoMixCopyContext(context), options);
}
- (id)playContext:(id)context options:(id)options viewURI:(id)uri {
    SGAutoMixPlayerAvailable(self);
    SGAutoMixPlayerBridgeRegisterPlayer(self);
    return %orig(SGAutoMixCopyContext(context), options, uri);
}
- (id)playContext:(id)context options:(id)options loggingParams:(id)logging origin:(id)origin {
    SGAutoMixPlayerAvailable(self);
    SGAutoMixPlayerBridgeRegisterPlayer(self);
    return %orig(SGAutoMixCopyContext(context), options, logging, origin);
}
- (id)executePlayCommand:(id)context options:(id)options loggingParams:(id)logging origin:(id)origin {
    SGAutoMixPlayerAvailable(self);
    SGAutoMixPlayerBridgeRegisterPlayer(self);
    return %orig(SGAutoMixCopyContext(context), options, logging, origin);
}
- (id)preparePlaybackOfContext:(id)context options:(id)options viewURI:(id)uri playOrigin:(id)origin {
    return %orig(SGAutoMixCopyContext(context), options, uri, origin);
}
- (id)preparePlaybackOfContext:(id)context options:(id)options viewURI:(id)uri {
    return %orig(SGAutoMixCopyContext(context), options, uri);
}
- (id)updateWithContext:(id)context {
    return %orig(SGAutoMixCopyContext(context));
}
%end

%hook ESPContextPlayerClientImpl
- (id)play:(id)request onResponse:(id)response {
    return %orig(SGAutoMixCopyRequest(request, YES), response);
}
- (id)preparePlay:(id)request onResponse:(id)response {
    return %orig(SGAutoMixCopyRequest(request, NO), response);
}
- (id)updateContext:(id)request onResponse:(id)response {
    return %orig(SGAutoMixCopyRequest(request, NO), response);
}
%end

%hook _TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation
- (id)initWithScheduler:(id)scheduler {
    id preferences = %orig;
    SGAutoMixPreferencesAvailable(preferences);
    return preferences;
}
- (BOOL)audioAutomix {
    SGAutoMixPreferencesAvailable(self);
    return %orig;
}
- (BOOL)audioCrossfade {
    SGAutoMixPreferencesAvailable(self);
    return %orig;
}
- (NSInteger)audioCrossfadeTime {
    SGAutoMixPreferencesAvailable(self);
    return %orig;
}
- (void)setAudioAutomix:(BOOL)value {
    SGAutoMixPreferenceChanged(self, @"automix", @(value));
    %orig;
    SGAutoMixPreferencesAvailable(self);
}
- (void)setAudioCrossfade:(BOOL)value {
    SGAutoMixPreferenceChanged(self, @"crossfade", @(value));
    %orig;
    SGAutoMixPreferencesAvailable(self);
}
- (void)setAudioCrossfadeTime:(NSInteger)value {
    SGAutoMixPreferenceChanged(self, @"time", @(value));
    %orig;
    SGAutoMixPreferencesAvailable(self);
}
%end

%hook SPTRemoteConfigCoreImpl
- (BOOL)setConfigurationProto:(id)configuration bootstrap:(BOOL)bootstrap {
    return %orig(SGAutoMixConfiguration(configuration), bootstrap);
}
%end

%ctor {
    if (!SGAutoMixRuntimeABISupported()) {
        SGLog(@"automix: runtime ABI check failed, disabled");
        return;
    }
    if (SGAutoMixEnabled()) {
        SGFlagForcer force = ^id(NSString *key) {
            return SGAutoMixForcedFlagValue(key);
        };
        SGRegisterFlagForcer(YES, force, force);
    }
    %init;
    SGAutoMixEchoOutDSPRegister();
    static SGAutoMixWatch *watch;
    watch = [SGAutoMixWatch new];
    SGAddPlayerStateObserver(watch);
    SGRequireClasses(@[@"SPTEsperantoPlayer", @"SPTPlayerContext", @"ESPContextPlayerClientImpl", @"ESPContext", @"SPTRemoteConfigCoreImpl",
        @"_TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation"]);
}
