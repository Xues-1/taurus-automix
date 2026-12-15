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

static BOOL sg_tier1Supported = NO;

BOOL SGAutoMixTier1Supported(void) {
    return sg_tier1Supported;
}

static BOOL sg_boolSelectorMatches(Class cls, SEL sel) {
    Method m = class_getInstanceMethod(cls, sel);
    return sg_methodMatches(m, "B", @[]) || sg_methodMatches(m, "c", @[]);
}

static BOOL sg_setBoolSelectorMatches(Class cls, SEL sel) {
    Method m = class_getInstanceMethod(cls, sel);
    return sg_methodMatches(m, "v", @[@"B"]) || sg_methodMatches(m, "v", @[@"c"]);
}

static BOOL sg_intSelectorMatches(Class cls, SEL sel) {
    Method m = class_getInstanceMethod(cls, sel);
    return sg_methodMatches(m, "q", @[]) || sg_methodMatches(m, "i", @[]);
}

static BOOL sg_setIntSelectorMatches(Class cls, SEL sel) {
    Method m = class_getInstanceMethod(cls, sel);
    return sg_methodMatches(m, "v", @[@"q"]) || sg_methodMatches(m, "v", @[@"i"]);
}

static BOOL sg_espMethodMatches(Class cls, SEL sel) {
    Method m = class_getInstanceMethod(cls, sel);
    return sg_methodMatches(m, "@", @[@"@", @"@"]) || sg_methodMatches(m, "v", @[@"@", @"@"]);
}

static BOOL sg_tier1ESPSupported(void) {
    Class espClient = NSClassFromString(@"ESPContextPlayerClientImpl");
    if (!espClient) return NO;
    return sg_espMethodMatches(espClient, @selector(play:onResponse:))
        && sg_espMethodMatches(espClient, @selector(preparePlay:onResponse:))
        && sg_espMethodMatches(espClient, @selector(updateContext:onResponse:));
}

static BOOL sg_tier1RemoteConfigSupported(void) {
    Class remoteCfg = NSClassFromString(@"SPTRemoteConfigCoreImpl");
    if (!remoteCfg) return NO;
    Method m = class_getInstanceMethod(remoteCfg, @selector(setConfigurationProto:bootstrap:));
    return sg_methodMatches(m, "B", @[@"@", @"B"])
        || sg_methodMatches(m, "c", @[@"@", @"c"])
        || sg_methodMatches(m, "B", @[@"@", @"c"])
        || sg_methodMatches(m, "c", @[@"@", @"B"]);
}

BOOL SGAutoMixRuntimeABISupported(void) {
    Class prefsCls = NSClassFromString(@"_TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation");
    Class espPlayer = NSClassFromString(@"SPTEsperantoPlayer");
    if (!prefsCls || !espPlayer) return NO;
    if (!sg_boolSelectorMatches(prefsCls, @selector(audioAutomix))) return NO;
    if (!sg_setBoolSelectorMatches(prefsCls, @selector(setAudioAutomix:))) return NO;
    if (!sg_boolSelectorMatches(prefsCls, @selector(audioCrossfade))) return NO;
    if (!sg_setBoolSelectorMatches(prefsCls, @selector(setAudioCrossfade:))) return NO;
    if (!sg_intSelectorMatches(prefsCls, @selector(audioCrossfadeTime))) return NO;
    if (!sg_setIntSelectorMatches(prefsCls, @selector(setAudioCrossfadeTime:))) return NO;
    return YES;
}

@interface SGAutoMixWatch : NSObject <SGPlayerStateObserver>
@end
@implementation SGAutoMixWatch
- (void)playerStateDidChange:(SPTPlayerState *)state {
    SGAutoMixPlayerStateChanged(state);
}
@end

%group SGAutoMixPlayer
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
%end

%group SGAutoMixTier1ESP
%hook ESPContextPlayerClientImpl
- (id)play:(id)request onResponse:(id)response {
    if (!request || (![request respondsToSelector:@selector(preparePlayRequest)] && ![request respondsToSelector:@selector(context)])) {
        return %orig;
    }
    @try {
        return %orig(SGAutoMixCopyRequest(request, YES), response);
    } @catch (NSException *exception) {
        SGLog(@"automix: ESP play guard fallback (%@)", exception.reason);
        return %orig;
    }
}
- (id)preparePlay:(id)request onResponse:(id)response {
    if (!request || ![request respondsToSelector:@selector(context)]) {
        return %orig;
    }
    @try {
        return %orig(SGAutoMixCopyRequest(request, NO), response);
    } @catch (NSException *exception) {
        SGLog(@"automix: ESP preparePlay guard fallback (%@)", exception.reason);
        return %orig;
    }
}
- (id)updateContext:(id)request onResponse:(id)response {
    if (!request || ![request respondsToSelector:@selector(context)]) {
        return %orig;
    }
    @try {
        return %orig(SGAutoMixCopyRequest(request, NO), response);
    } @catch (NSException *exception) {
        SGLog(@"automix: ESP updateContext guard fallback (%@)", exception.reason);
        return %orig;
    }
}
%end
%end

%group SGAutoMixPrefs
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
%end

%group SGAutoMixTier1RemoteConfig
%hook SPTRemoteConfigCoreImpl
- (BOOL)setConfigurationProto:(id)configuration bootstrap:(BOOL)bootstrap {
    if (![configuration isKindOfClass:NSData.class]) return %orig;
    @try {
        return %orig(SGAutoMixConfiguration(configuration), bootstrap);
    } @catch (NSException *exception) {
        SGLog(@"automix: remoteConfig guard fallback (%@)", exception.reason);
        return %orig;
    }
}
%end
%end

%ctor {
    if (!SGAutoMixRuntimeABISupported()) {
        SGLog(@"automix: core player/prefs ABI check failed, disabled");
        return;
    }
    %init(SGAutoMixPlayer);
    %init(SGAutoMixPrefs);

    BOOL espOK = sg_tier1ESPSupported();
    BOOL rcOK = sg_tier1RemoteConfigSupported();
    if (espOK) %init(SGAutoMixTier1ESP);
    if (rcOK) %init(SGAutoMixTier1RemoteConfig);
    sg_tier1Supported = espOK && rcOK;

    if (sg_tier1Supported) {
        if (SGAutoMixEnabled()) {
            SGFlagForcer force = ^id(NSString *key) {
                return SGAutoMixForcedFlagValue(key);
            };
            SGRegisterFlagForcer(YES, force, force);
        }
    } else {
        SGLog(@"automix: Tier 1 ABI unavailable (esp=%d rc=%d), degrading gracefully to Tier 2/3", espOK, rcOK);
    }
    SGAutoMixEchoOutDSPRegister();
    static SGAutoMixWatch *watch;
    watch = [SGAutoMixWatch new];
    SGAddPlayerStateObserver(watch);
    SGRequireClasses(@[@"SPTEsperantoPlayer", @"SPTPlayerContext",
        @"_TtC31Preferences_CorePreferencesImpl28SPTPreferencesImplementation"]);
}
