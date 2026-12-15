// Connect owns remote volume; MPVolumeView continues to own local volume. The observer reads the
// service again rather than caching an unlabelled callback's value across a device switch.
#import <objc/runtime.h>
#import <stdatomic.h>
#import <os/lock.h>
#import "Core/SGCore.h"
#import "Player.h"
#import "PlayerConnectVolume.h"
#import "PlayerRouteModel.h"

@protocol SGRConnectEntity <NSObject>
- (BOOL)isSelf;
- (BOOL)isVolumeSupported;
- (NSString *)connectStateIdentifier;
@end
@protocol SGRConnectAggregator <NSObject>
- (id<SGRConnectEntity>)activeConnectEntity;
- (BOOL)isPlayingRemotely;
@end
@protocol SGRConnectVolume <NSObject>
- (double)connectVolume;
- (void)add:(id)observer;
- (void)setVolume:(double)value reason:(NSString *)reason;
@end
@protocol SGRConnectVolumeService
- (id)provideVolumeImpl;
@end
@protocol SGRConnectAggregatorService
- (id)provideConnectAggregatorLegacyAPI;
@end
@protocol SGRConnectAggregatorEvents
- (void)aggregator:(id)aggregator didUpdateActiveConnectEntity:(id)entity;
@end
@protocol SGRConnectVolumeCallbacks
- (void)connectVolumeDidChangeToValue:(double)value;
- (void)remoteMediaSessionVolumeDidChangeToValue:(double)value;
- (void)groupedDeviceVolumeDidChangeToValue:(double)value groupDeviceIdentifier:(NSString *)identifier;
@end

NSNotificationName const SGRConnectVolumeChangedNotification = @"SGRConnectVolumeChangedNotification";
static __weak id<SGRConnectVolume> sg_volume;
static os_unfair_lock sg_aggregatorLock = OS_UNFAIR_LOCK_INIT;
static _Atomic uint64_t nextTicket;
static uint64_t lastAcceptedTicket;
typedef NS_ENUM(NSUInteger, Locality) { Unknown, Local, Remote };
@interface SGRConnectBinding : NSObject
@property(nonatomic, weak) id<SGRConnectAggregator> provider;
@property(nonatomic) BOOL valid;
@property(nonatomic) Locality locality;
@property(nonatomic) uint64_t entitySequence;
@end
@implementation SGRConnectBinding
@end
static SGRConnectBinding *currentBinding;
static BOOL sg_abiRejected;
static BOOL sg_capable;

// Runtime encodings may name an object's class; it is still an Objective-C object, not a block.
static BOOL sameType(const char *actual, const char *expected) {
    if (actual[0] == '@' && (actual[1] == '\0' || actual[1] == '"') &&
        expected[0] == '@' && (expected[1] == '\0' || expected[1] == '"')) return YES;
    return strcmp(actual, expected) == 0;
}

static BOOL sameSignature(const char *actual, const char *expected) {
    if (!actual || !expected) return NO;
    NSMethodSignature *a = [NSMethodSignature signatureWithObjCTypes:actual];
    NSMethodSignature *e = [NSMethodSignature signatureWithObjCTypes:expected];
    if (a.numberOfArguments != e.numberOfArguments || !sameType(a.methodReturnType, e.methodReturnType)) return NO;
    for (NSUInteger i = 0; i < e.numberOfArguments; i++) {
        if (!sameType([a getArgumentTypeAtIndex:i], [e getArgumentTypeAtIndex:i])) return NO;
    }
    return YES;
}

static BOOL matchesContract(Class cls, Protocol *contract) {
    unsigned int count = 0;
    struct objc_method_description *methods = protocol_copyMethodDescriptionList(contract, YES, YES, &count);
    BOOL valid = cls != Nil;
    for (unsigned int i = 0; valid && i < count; i++) {
        Method method = class_getInstanceMethod(cls, methods[i].name);
        valid = method && sameSignature(method_getTypeEncoding(method), methods[i].types);
        if (!valid) SGLog(@"Connect volume disabled: %@ %@ signature", NSStringFromClass(cls), NSStringFromSelector(methods[i].name));
    }
    free(methods);
    return valid;
}

static BOOL acceptsObject(id object, Protocol *contract) {
    if (!sg_capable || !object) return NO;
    if (matchesContract(object_getClass(object), contract)) return YES;
    // A changed private API disables this capability for the process, including later valid providers.
    sg_capable = NO;
    sg_volume = nil;
    [NSNotificationCenter.defaultCenter postNotificationName:SGRConnectVolumeChangedNotification object:nil];
    return NO;
}

typedef struct {
    SGRConnectBinding *binding;
    uint64_t sequence;
} VolumeTarget;

static BOOL observeRoute(id *remoteEntity, VolumeTarget *target) {
    os_unfair_lock_lock(&sg_aggregatorLock);
    SGRConnectBinding *binding = currentBinding;
    id<SGRConnectAggregator> provider = binding.valid ? binding.provider : nil;
    BOOL rejected = target && sg_abiRejected;
    if (target) {
        target->binding = binding;
        target->sequence = binding.entitySequence;
    }
    os_unfair_lock_unlock(&sg_aggregatorLock);
    BOOL remote = !rejected && ((binding && !binding.valid) || [provider isPlayingRemotely]);
    if (remoteEntity) *remoteEntity = remote ? [provider activeConnectEntity] : nil;
    return remote;
}

BOOL SGRConnectObserve(id *remoteEntity) {
    return observeRoute(remoteEntity, NULL);
}

BOOL SGRConnectIsPlayingRemotely(void) {
    return SGRConnectObserve(NULL);
}

id SGRRemoteConnectEntity(void) {
    id entity;
    SGRConnectObserve(&entity);
    return entity;
}

static Locality locality(id<SGRConnectAggregator> aggregator, id<SGRConnectEntity> entity) {
    if ([aggregator isPlayingRemotely]) return Remote;
    Method method = class_getInstanceMethod(object_getClass(entity), @selector(isSelf));
    if (!method || !sameSignature(method_getTypeEncoding(method),
        protocol_getMethodDescription(@protocol(SGRConnectEntity), @selector(isSelf), YES, YES).types)) return Unknown;
    return [entity isSelf] ? Local : Remote;
}

static id<SGRConnectVolume> readVolume(double *value) {
    if (!NSThread.isMainThread) return nil;
    id<SGRConnectVolume> volume = sg_volume;
    if (!acceptsObject(volume, @protocol(SGRConnectVolume))) return nil;
    VolumeTarget target;
    id entity;
    if (!observeRoute(&entity, &target)) return nil;
    if (!acceptsObject(entity, @protocol(SGRConnectEntity)) || [entity isSelf] || ![entity isVolumeSupported]) return nil;
    NSString *key = [entity connectStateIdentifier];
    if (![key isKindOfClass:NSString.class] || !key.length) return nil;
    double current = [volume connectVolume];
    if (!isfinite(current) || current < 0 || current > 1) return nil;
    os_unfair_lock_lock(&sg_aggregatorLock);
    BOOL authorized = !sg_abiRejected && currentBinding == target.binding && target.binding.entitySequence == target.sequence;
    os_unfair_lock_unlock(&sg_aggregatorLock);
    if (!authorized || volume != sg_volume) return nil;
    if (value) *value = current;
    return volume;
}

BOOL SGRConnectReadVolume(double *value) {
    return readVolume(value) != nil;
}

BOOL SGRConnectSetVolume(double value) {
    if (!isfinite(value)) return NO;
    id<SGRConnectVolume> volume = readVolume(NULL);
    if (!volume) return NO;
    [volume setVolume:MIN(1, MAX(0, value)) reason:@"DevicePickerUIImpl"];
    return YES;
}

static void onMain(dispatch_block_t block) {
    if (NSThread.isMainThread) block();
    else dispatch_async(dispatch_get_main_queue(), block);
}

static void volumeChanged(void) {
    [NSNotificationCenter.defaultCenter postNotificationName:SGRConnectVolumeChangedNotification object:nil];
}

@interface SGRConnectVolumeObserver : NSObject <SGRConnectVolumeCallbacks>
@end
@implementation SGRConnectVolumeObserver
+ (void)initialize {
    if (self != SGRConnectVolumeObserver.class) return;
    Protocol *protocol = objc_getProtocol("SPTConnectVolumeObserver");
    if (protocol) class_addProtocol(self, protocol);
}
- (void)connectVolumeDidChangeToValue:(double)value { onMain(^{ volumeChanged(); }); }
- (void)remoteMediaSessionVolumeDidChangeToValue:(double)value { onMain(^{ volumeChanged(); }); }
- (void)groupedDeviceVolumeDidChangeToValue:(double)value groupDeviceIdentifier:(NSString *)identifier {}
@end

static SGRConnectVolumeObserver *observer(void) {
    static SGRConnectVolumeObserver *value;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ value = [SGRConnectVolumeObserver new]; });
    return value;
}

static void provideVolume(id volume) {
    onMain(^{
        if (!sg_capable || volume == sg_volume) return;
        if (volume && !acceptsObject(volume, @protocol(SGRConnectVolume))) return;
        os_unfair_lock_lock(&sg_aggregatorLock);
        if (sg_abiRejected) { os_unfair_lock_unlock(&sg_aggregatorLock); return; }
        sg_volume = volume;
        os_unfair_lock_unlock(&sg_aggregatorLock);
        [sg_volume add:observer()];
        volumeChanged();
    });
}

// Under the lock. Tickets order provider returns, not entity events from the same binding.
static BOOL needsBinding(id provider, uint64_t ticket) {
    if (ticket < lastAcceptedTicket) return NO;
    if (lastAcceptedTicket && (provider ? currentBinding.provider == provider : !currentBinding)) {
        lastAcceptedTicket = ticket;
        return NO;
    }
    return YES;
}

static void provideAggregator(id provider, uint64_t ticket) {
    os_unfair_lock_lock(&sg_aggregatorLock);
    if (!needsBinding(provider, ticket)) { os_unfair_lock_unlock(&sg_aggregatorLock); return; }
    SGRConnectBinding *binding = nil;
    if (provider) {
        os_unfair_lock_unlock(&sg_aggregatorLock);
        BOOL valid = matchesContract(object_getClass(provider), @protocol(SGRConnectAggregator));
        os_unfair_lock_lock(&sg_aggregatorLock);
        if (!needsBinding(provider, ticket)) { os_unfair_lock_unlock(&sg_aggregatorLock); return; }
        binding = [SGRConnectBinding new];
        binding.provider = provider;
        binding.valid = valid;
        if (!valid) sg_abiRejected = YES;
    }
    currentBinding = binding;
    lastAcceptedTicket = ticket;
    SGRAppleProductsInvalidate();
    os_unfair_lock_unlock(&sg_aggregatorLock);
    onMain(^{
        Locality baseline = binding.valid ? locality(provider, [provider activeConnectEntity]) : Unknown;
        os_unfair_lock_lock(&sg_aggregatorLock);
        BOOL current = currentBinding == binding;
        if (current && binding && !binding.entitySequence) binding.locality = baseline;
        BOOL notifyVolume = sg_capable && (current || sg_abiRejected);
        if (sg_abiRejected) { sg_capable = NO; sg_volume = nil; }
        os_unfair_lock_unlock(&sg_aggregatorLock);
        if (current) [NSNotificationCenter.defaultCenter postNotificationName:SGRConnectEntityChanged object:nil];
        if (notifyVolume) volumeChanged();
    });
}

static BOOL recordLocality(SGRConnectBinding *binding, uint64_t sequence, Locality value, BOOL refreshed) {
    os_unfair_lock_lock(&sg_aggregatorLock);
    if (currentBinding == binding && binding.entitySequence == sequence) {
        binding.locality = value;
        if (!refreshed && value != Local) {
            SGRAppleProductsInvalidate();
            refreshed = YES;
        }
    }
    os_unfair_lock_unlock(&sg_aggregatorLock);
    return refreshed;
}

%group ConnectVolume
%hook _TtC18Connect_VolumeImpl17VolumeServiceImpl
- (id)provideVolumeImpl {
    id volume = %orig;
    provideVolume(volume);
    return volume;
}
%end
%hook _TtC18Connect_VolumeImpl10VolumeImpl
- (void)add:(id)value {
    %orig;
    provideVolume(self);
}
%end
%end
%group ConnectEntity
%hook _TtC22Connect_AggregatorImpl24ConnectAggregatorService
- (id)provideConnectAggregatorLegacyAPI {
    uint64_t ticket = atomic_fetch_add_explicit(&nextTicket, 1, memory_order_relaxed) + 1;
    id aggregator = %orig;
    provideAggregator(aggregator, ticket);
    return aggregator;
}
%end
%hook _TtC18Connect_VolumeImpl21AggregatorEventSource
- (void)aggregator:(id)aggregator didUpdateActiveConnectEntity:(id)entity {
    os_unfair_lock_lock(&sg_aggregatorLock);
    SGRConnectBinding *binding = currentBinding;
    BOOL preFirst = !lastAcceptedTicket;
    BOOL matched = binding.valid && aggregator && aggregator == binding.provider;
    uint64_t sequence = matched ? ++binding.entitySequence : 0;
    BOOL refresh = preFirst || (matched && binding.locality != Local);
    if (matched) binding.locality = Unknown;
    if (refresh) SGRAppleProductsInvalidate();
    os_unfair_lock_unlock(&sg_aggregatorLock);
    if (matched) refresh = recordLocality(binding, sequence, locality(aggregator, entity), refresh);
    %orig;
    if (!matched && !preFirst) return;
    if (matched) refresh = recordLocality(binding, sequence, locality(aggregator, entity), refresh);
    onMain(^{
        os_unfair_lock_lock(&sg_aggregatorLock);
        BOOL ownsProvider = preFirst ? !lastAcceptedTicket : currentBinding == binding;
        os_unfair_lock_unlock(&sg_aggregatorLock);
        if (!ownsProvider) return;
        if (refresh) [NSNotificationCenter.defaultCenter postNotificationName:SGRConnectEntityChanged object:nil];
        if (matched && sg_capable) volumeChanged();
    });
}
%end
%end

%ctor {
    if (!SGRedesignedUI()) return;
    if (!matchesContract(NSClassFromString(@"_TtC22Connect_AggregatorImpl24ConnectAggregatorService"), @protocol(SGRConnectAggregatorService)) ||
        !matchesContract(NSClassFromString(@"_TtC18Connect_VolumeImpl21AggregatorEventSource"), @protocol(SGRConnectAggregatorEvents))) return;
    %init(ConnectEntity);
    if (!SGRPlayerVolumeOn()) return;
    NSDictionary<NSString *, Protocol *> *contracts = @{
        @"_TtC18Connect_VolumeImpl17VolumeServiceImpl": @protocol(SGRConnectVolumeService),
        @"_TtC18Connect_VolumeImpl10VolumeImpl": @protocol(SGRConnectVolume),
    };
    for (NSString *name in contracts) {
        if (!matchesContract(NSClassFromString(name), contracts[name])) return;
    }
    Protocol *callbacks = objc_getProtocol("SPTConnectVolumeObserver");
    if (!callbacks) return;
    unsigned int count = 0;
    struct objc_method_description *methods = protocol_copyMethodDescriptionList(@protocol(SGRConnectVolumeCallbacks), YES, YES, &count);
    BOOL valid = YES;
    for (unsigned int i = 0; valid && i < count; i++) {
        struct objc_method_description actual = protocol_getMethodDescription(callbacks, methods[i].name, YES, YES);
        if (!actual.name) actual = protocol_getMethodDescription(callbacks, methods[i].name, NO, YES);
        valid = sameSignature(actual.types, methods[i].types);
        if (!valid) SGLog(@"Connect volume disabled: observer %@ signature", NSStringFromSelector(methods[i].name));
    }
    free(methods);
    if (!valid) return;
    sg_capable = YES;
    %init(ConnectVolume);
}
