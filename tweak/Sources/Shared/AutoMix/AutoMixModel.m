#import "AutoMix.h"
#import "Core/SGPrefs.h"
#import "Shared/AdBlock/Protobuf.h"
#include <math.h>

NSNotificationName const SGAutoMixStatusDidChangeNotification = @"spotifyglass.automix.statusChanged";

BOOL SGAutoMixSupportedVersion(NSString *version) {
    return [version isEqualToString:@"9.1.90"] || [version isEqualToString:@"9.1.94"] || [version hasPrefix:@"9.2."];
}

BOOL SGAutoMixEnabled(void) {
    return SGFlag(SGKeyAutoMix, NO);
}

BOOL SGAutoMixUsesBeatMatching(void) {
    return SGAutoMixCurrentStyle() == SGAutoMixBeatMatched;
}

BOOL SGAutoMixSmartShuffleEnabled(void) {
    return SGFlag(SGKeyAutoMixSmartShuffle, YES);
}

BOOL SGAutoMixPreserveHandQueue(void) {
    return SGFlag(SGKeyAutoMixPreserveQueue, YES);
}

BOOL SGAutoMixEchoOutEnabled(void) {
    return SGFlag(SGKeyAutoMixEchoOut, YES);
}

BOOL SGAutoMixDualDeckEnabled(void) {
    return SGFlag(SGKeyAutoMixDualDeck, YES);
}

NSInteger SGAutoMixBlendSeconds(void) {
    return MAX(1, MIN(12, SGInt(SGKeyAutoMixLength, 5)));
}

BOOL SGAutoMixContextAllowed(NSString *uri) {
    if (![uri isKindOfClass:NSString.class]) return NO;
    if ([uri hasPrefix:@"context://"]) uri = [uri substringFromIndex:10];
    NSArray<NSString *> *parts = [uri componentsSeparatedByString:@":"];
    if (parts.count < 2 || ![parts[0] isEqualToString:@"spotify"]) return NO;
    NSString *kind = parts[1];
    if (parts.count == 2) return [kind isEqualToString:@"collection"];
    if ([kind isEqualToString:@"collection"] || [kind isEqualToString:@"user"]) {
        return [parts.lastObject isEqualToString:@"tracks"] ||
               [parts.lastObject isEqualToString:@"collection"] ||
               [parts containsObject:@"playlist"];
    }
    return [kind isEqualToString:@"playlist"] || [kind isEqualToString:@"album"] ||
           [kind isEqualToString:@"station"] || [kind isEqualToString:@"radio"] ||
           [kind isEqualToString:@"artist"];
}

BOOL SGAutoMixTrackAllowed(NSString *uri, NSString *provider) {
    return [uri isKindOfClass:NSString.class] && [uri hasPrefix:@"spotify:track:"];
}

static BOOL hasPositiveNumber(id value) {
    double number = 0;
    if ([value isKindOfClass:NSNumber.class]) number = [value doubleValue];
    else if ([value isKindOfClass:NSString.class]) {
        NSScanner *scanner = [NSScanner scannerWithString:value];
        if (![scanner scanDouble:&number] || !scanner.isAtEnd) return NO;
    } else return NO;
    return isfinite(number) && number > 0;
}

BOOL SGAutoMixHasTransition(NSDictionary *metadata) {
    if (![metadata isKindOfClass:NSDictionary.class]) return NO;
    id uri = metadata[@"automix.transition_uri"];
    if ([uri isKindOfClass:NSString.class] && [uri length]) return YES;
    for (NSString *key in @[@"audio.fade_out_duration", @"audio.fade_overlap"]) {
        if (hasPositiveNumber(metadata[key])) return YES;
    }
    if ([metadata[@"automix.mode"] isEqual:@"default"]
        && hasPositiveNumber(metadata[@"automix.fade_out_cuepoint.position"])
        && hasPositiveNumber(metadata[@"automix.fade_out_cuepoint.tempo"])) {
        return YES;
    }
    return NO;
}

NSDictionary *SGAutoMixContextMetadata(NSString *uri, NSDictionary *metadata) {
    if (!SGAutoMixEnabled() || !SGAutoMixUsesBeatMatching() || !SGAutoMixContextAllowed(uri)) return nil;
    if (metadata && ![metadata isKindOfClass:NSDictionary.class]) return nil;
    if (metadata[@"automix.mode"] != nil) return nil;
    NSMutableDictionary *patched = metadata ? [metadata mutableCopy] : [NSMutableDictionary dictionary];
    patched[@"automix.mode"] = @"regular";
    patched[@"automix.ignore_setting"] = @"true";
    patched[@"automix.queue"] = @"true";
    patched[@"automix.autoplay"] = @"true";
    return patched;
}

static NSDictionary<NSString *, NSNumber *> *playbackFlags(void) {
    static NSDictionary<NSString *, NSNumber *> *flags;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        flags = @{
            @"core-automix.automix_enabled": @YES,
            @"core-playback-setup.crossfade_enabled": @YES,
            @"ios-feature-settings.automix_enabled": @YES,
            @"ios-feature-settings.crossfade_enabled": @YES,
            @"ios-feature-settings.use_playback_settings_crossfade": @NO,
            @"playback-settings.use_playback_settings_crossfade": @NO,
        };
    });
    return flags;
}

id SGAutoMixForcedFlagValue(NSString *key) {
    return playbackFlags()[key];
}

NSData *SGAutoMixConfiguration(NSData *configuration) {
    if (!SGAutoMixEnabled() || ![configuration isKindOfClass:NSData.class]) return configuration;
    NSMutableArray<SGPBField *> *fields = SGPBParse(configuration);
    if (!fields) return configuration;
    NSDictionary<NSString *, NSNumber *> *required = playbackFlags();
    NSMutableSet *found = [NSMutableSet set];
    for (SGPBField *field in fields) {
        if (field.number != 3 || field.wire != 2) continue;
        NSMutableArray<SGPBField *> *value = SGPBParse(field.payload);
        NSArray<SGPBField *> *identifier = SGPBParse(SGPBFirst(value, 1).payload);
        NSString *component = SGPBText(SGPBFirst(identifier, 1));
        NSString *property = SGPBText(SGPBFirst(identifier, 2));
        if (!component || !property) continue;
        NSString *key = [NSString stringWithFormat:@"%@.%@", component, property];
        NSNumber *forced = required[key];
        if (!forced) continue;
        [found addObject:key];
        NSIndexSet *oldValue = [value indexesOfObjectsPassingTest:^BOOL(SGPBField *entry, NSUInteger idx, BOOL *stop) {
            return entry.number >= 3 && entry.number <= 5;
        }];
        [value removeObjectsAtIndexes:oldValue];
        [value addObject:SGPBBytes(3, SGPBSerialize(@[SGPBVarint(1, forced.boolValue)]))];
        field.payload = SGPBSerialize(value);
    }
    for (NSString *key in [required.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        if ([found containsObject:key]) continue;
        NSRange separator = [key rangeOfString:@"."];
        NSString *component = [key substringToIndex:separator.location];
        NSString *property = [key substringFromIndex:separator.location + 1];
        NSData *identifier = SGPBSerialize(@[SGPBString(1, component), SGPBString(2, property)]);
        [fields addObject:SGPBBytes(3, SGPBSerialize(@[SGPBBytes(1, identifier),
            SGPBBytes(3, SGPBSerialize(@[SGPBVarint(1, required[key].boolValue)]))]))];
    }
    return SGPBSerialize(fields);
}
