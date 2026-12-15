#import "PlayerRouteModel.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import <stdatomic.h>
#import "Player.h"
#import "PlayerConnectVolume.h"

NSNotificationName const SGRAppleProductChangedNotification = @"SGRAppleProductChangedNotification";
NSNotificationName const SGRAppleProductResetNotification = @"SGRAppleProductResetNotification";

static const NSTimeInterval kReadTimeout = 10;
static const NSTimeInterval kRetryDelay = 2;
// How long an output read for the first time keeps the footer off the generic speaker: AirPods 4 answered in 0.3 to 1.8 s
// on an iPhone 17, so most first reads land inside it and the speaker is drawn only when no answer comes.
static const NSTimeInterval kFirstSightHold = 1.5;
static CBUUID *infoService(void) { return [CBUUID UUIDWithString:@"180A"]; }
static CBUUID *pnpID(void) { return [CBUUID UUIDWithString:@"2A50"]; }

@interface SGRProductRead : NSObject <CBCentralManagerDelegate, CBPeripheralDelegate>
- (void)startNamed:(NSString *)name;
- (void)cancel;
@end

static NSString *activeUID, *activeSymbol;
static NSUInteger activeEpoch;
static NSTimeInterval activeStart;
// The active read ended without a product and tries no more: the first sight holds nothing then.
static BOOL activeEnded;
static NSUInteger terminalEpoch = NSNotFound;
static BOOL retrySpent;
static SGRProductRead *activeRead;
static _Atomic NSUInteger routeEpoch;

void SGRAppleProductsInvalidate(void) {
    @synchronized (SGRProductRead.class) {
        atomic_fetch_add(&routeEpoch, 1);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        if (activeEpoch != SGRAppleProductsEpoch()) SGRAppleProductsStop();
    });
}

NSUInteger SGRAppleProductsEpoch(void) {
    return atomic_load(&routeEpoch);
}

BOOL SGRAppleProductsTerminal(NSUInteger epoch) {
    return epoch == terminalEpoch;
}

// Each Bluetooth output's Apple product ID, by its port UID (its address), once read: kept across epochs and launches.
// The epoch moves on every route notice and Connect provider call, and AirPods with a name that says nothing (renamed)
// drew the generic speaker for the second each new read takes (issue #131). The UID names one physical accessory, whose
// model never changes; the ID, not its glyph, is kept, so an iOS that draws a newer glyph uses it. Locked by
// SGRProductRead.class.
static BOOL validProductID(NSNumber *number) {
    if (![number isKindOfClass:NSNumber.class] || CFGetTypeID((__bridge CFTypeRef)number) == CFBooleanGetTypeID()) return NO;
    double d = number.doubleValue;
    return isfinite(d) && floor(d) == d && d >= 0 && d <= UINT16_MAX;
}

static NSNumber *productID(id entry) {
    if ([entry isKindOfClass:NSDictionary.class])
        entry = [@YES isEqual:entry[@"manual"]] ? entry[@"id"] : nil;
    return validProductID(entry) ? entry : nil;
}

static NSMutableDictionary *knownProducts(void) {
    static NSMutableDictionary *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        known = [NSMutableDictionary dictionary];
        NSDictionary *stored = [NSUserDefaults.standardUserDefaults dictionaryForKey:SGRKeyPlayerBluetoothProducts];
        for (id uid in stored) if ([uid isKindOfClass:NSString.class] && productID(stored[uid])) known[uid] = stored[uid];
    });
    return known;
}

NSNumber *SGRAppleKnownProduct(NSString *uid) {
    if (!uid.length) return nil;
    NSMutableDictionary *cache = knownProducts();
    @synchronized (SGRProductRead.class) {
        return productID(cache[uid]);
    }
}

static NSDictionary *setEntry(NSMutableDictionary *cache, NSString *uid, id entry) {
    id old = cache[uid];
    if (old == entry || [old isEqual:entry]) return nil;
    cache[uid] = entry;
    return [cache copy];
}

static void publishCommit(NSDictionary *snapshot, NSString *symbol) {
    if (snapshot) [NSUserDefaults.standardUserDefaults setObject:snapshot forKey:SGRKeyPlayerBluetoothProducts];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRAppleProductChangedNotification object:symbol];
}

static NSString *readSymbol(NSString *uid, NSUInteger epoch) {
    return activeEpoch == epoch && [activeUID isEqual:uid] && activeSymbol.length ? activeSymbol : nil;
}

BOOL SGRAppleProductChooseForEpoch(NSString *uid, NSNumber *product, NSUInteger epoch) {
    if (!uid.length || (product && !validProductID(product))) return NO;
    NSMutableDictionary *cache = knownProducts();
    NSDictionary *snapshot;
    @synchronized (SGRProductRead.class) {
        if (epoch != SGRAppleProductsEpoch() || readSymbol(uid, epoch)) return NO;
        snapshot = setEntry(cache, uid, product ? @{@"id": product, @"manual": @YES} : nil);
    }
    if (snapshot) publishCommit(snapshot, nil);
    return YES;
}

void SGRAppleProductChoose(NSString *uid, NSNumber *product) {
    SGRAppleProductChooseForEpoch(uid, product, SGRAppleProductsEpoch());
}

NSString *SGRAppleKnownProductSymbol(NSString *uid) {
    NSNumber *product = SGRAppleKnownProduct(uid);
    return product ? SGRPlayerBluetoothProductSymbol(product.unsignedIntegerValue) : nil;
}

NSString *SGRAppleProductSymbolForUID(NSString *uid) {
    @synchronized (SGRProductRead.class) {
        return readSymbol(uid, SGRAppleProductsEpoch());
    }
}

static BOOL retryableReadError(NSError *error) {
    if (![error.domain isEqual:CBATTErrorDomain]) return YES;
    switch (error.code) {
        case CBATTErrorReadNotPermitted:
        case CBATTErrorInsufficientAuthentication:
        case CBATTErrorInsufficientAuthorization:
        case CBATTErrorInsufficientEncryption:
        case CBATTErrorInsufficientEncryptionKeySize:
        case CBATTErrorRequestNotSupported:
        case CBATTErrorAttributeNotFound:
        case CBATTErrorInvalidHandle:
        case CBATTErrorUnsupportedGroupType:
        case CBATTErrorInvalidAttributeValueLength:
            return NO;
        default:
            return YES;
    }
}

// CoreBluetooth callbacks have no request ID. A retry needs its own central (and thus its own
// connection and GATT objects), not just a different delegate on a reused central.
static NSString *accessoryName(NSString *name) {
    name = [[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
            precomposedStringWithCanonicalMapping];
    return [[name stringByReplacingOccurrencesOfString:@"’" withString:@"'"]
            stringByReplacingOccurrencesOfString:@"‘" withString:@"'"];
}

@implementation SGRProductRead {
    CBCentralManager *_central;
    CBPeripheral *_reading;
    CBCharacteristic *_requested;
    dispatch_source_t _deadline, _retryTimer;
    BOOL _started;
    NSMutableArray<CBPeripheral *> *_remaining;
    // How many connected accessories carry the output's name: only the one there is speaks for the output.
    NSUInteger _candidates;
    NSString *_name, *_symbol;
    // An Apple product a peripheral gave. AirPods' two buds are two peripherals with IDs of their own (AirPods 4: 0x201B
    // and 0x201C, seen on an iPhone 17) and the same glyph, checked below: either one stands for the pair.
    NSNumber *_product;
}

- (void)startNamed:(NSString *)name {
    if (CBManager.authorization != CBManagerAuthorizationAllowedAlways) { [self cancel]; return; }
    _name = [name copy];
    _central = [[CBCentralManager alloc] initWithDelegate:self queue:nil
                                                  options:@{CBCentralManagerOptionShowPowerAlertKey: @NO}];
}

- (void)endConnection {
    if (_deadline) {
        dispatch_source_cancel(_deadline);
        _deadline = nil;
    }
    CBPeripheral *peripheral = _reading;
    _reading = nil;
    _requested = nil;
    peripheral.delegate = nil;
    if (peripheral && _central.state == CBManagerStatePoweredOn) [_central cancelPeripheralConnection:peripheral];
}

- (void)cancel {
    if (self != activeRead) return;
    _central.delegate = nil;
    if (_retryTimer) {
        dispatch_source_cancel(_retryTimer);
        _retryTimer = nil;
    }
    [self endConnection];
    activeRead = nil;
}

- (void)finishFailedRead:(BOOL)transient {
    [self endConnection];
    _remaining = nil;
    _symbol = nil;
    if (!transient || retrySpent || activeEpoch != SGRAppleProductsEpoch() ||
        CBManager.authorization != CBManagerAuthorizationAllowedAlways) {
        // The footer drops the first sight's neutral glyph now, not when the hold would have run out.
        if (self == activeRead && !activeEnded) {
            activeEnded = YES;
            dispatch_async(dispatch_get_main_queue(), ^{
                [NSNotificationCenter.defaultCenter postNotificationName:SGRAppleProductChangedNotification object:nil];
            });
        }
        return;
    }
    retrySpent = YES;
    __weak SGRProductRead *weakSelf = self;
    _retryTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_retryTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kRetryDelay * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER, 0);
    dispatch_source_set_event_handler(_retryTimer, ^{
        SGRProductRead *read = weakSelf;
        if (!read || read != activeRead || activeEpoch != SGRAppleProductsEpoch()) return;
        [read cancel];
        activeRead = [SGRProductRead new];
        [activeRead startNamed:read->_name];
    });
    dispatch_resume(_retryTimer);
}

- (void)commitSymbol:(NSString *)symbol {
    NSUInteger epoch = SGRAppleProductsEpoch();
    if (SGRConnectIsPlayingRemotely()) { [self cancel]; return; }
    NSMutableDictionary *cache = knownProducts();
    NSDictionary *snapshot = nil;
    @synchronized (SGRProductRead.class) {
        if (self != activeRead || activeEpoch != epoch || epoch != SGRAppleProductsEpoch()) return;
#ifdef SGR_PRODUCT_COMMIT_VALIDATED
        SGR_PRODUCT_COMMIT_VALIDATED();
#endif
        activeSymbol = symbol;
        if (symbol || [cache[activeUID] isKindOfClass:NSNumber.class])
            snapshot = setEntry(cache, activeUID, symbol ? _product : nil);
    }
    if (symbol || snapshot) publishCommit(snapshot, symbol);
}

- (void)readNext {
    if (activeEpoch != SGRAppleProductsEpoch()) { [self cancel]; return; }
    _reading = _remaining.lastObject;
    if (!_reading) {
        NSString *symbol = _symbol;
        if (!symbol) { [self finishFailedRead:YES]; return; }
        [self commitSymbol:symbol];
        return;
    }
    [_remaining removeLastObject];
    _reading.delegate = self;
    [_central connectPeripheral:_reading options:nil];
    CBPeripheral *peripheral = _reading;
    __weak SGRProductRead *weakSelf = self;
    _deadline = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(_deadline, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kReadTimeout * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER, 0);
    dispatch_source_set_event_handler(_deadline, ^{
        SGRProductRead *read = weakSelf;
        if (read && [read owns:peripheral]) [read finishFailedRead:YES];
    });
    dispatch_resume(_deadline);
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (self != activeRead || central != _central) return;
    if (activeEpoch != SGRAppleProductsEpoch()) { [self cancel]; return; }
    if (central.state != CBManagerStatePoweredOn) {
        BOOL resetting = central.state == CBManagerStateUnknown || central.state == CBManagerStateResetting;
        if (resetting && !_started) return;
        if (!resetting) terminalEpoch = activeEpoch + 1;
        SGRAppleProductsInvalidate();
        SGRAppleProductsStop();
        [NSNotificationCenter.defaultCenter postNotificationName:resetting ? SGRAppleProductResetNotification :
                                                            SGRAppleProductChangedNotification object:nil];
        return;
    }
    if (_started) return;
    _started = YES;
    _remaining = [NSMutableArray array];
    NSArray *connected = [central retrieveConnectedPeripheralsWithServices:@[infoService()]];
    for (CBPeripheral *p in connected) if ([accessoryName(p.name) isEqual:_name]) [_remaining addObject:p];
    _candidates = _remaining.count;
    if (connected.count && !_remaining.count) { [self finishFailedRead:NO]; return; }
    [self readNext];
}

- (BOOL)owns:(CBPeripheral *)peripheral {
    return self == activeRead && activeEpoch == SGRAppleProductsEpoch() && peripheral == _reading;
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    if ([self owns:peripheral]) [peripheral discoverServices:@[infoService()]];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if ([self owns:peripheral]) [self finishFailedRead:YES];
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    if ([self owns:peripheral]) [self finishFailedRead:YES];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (![self owns:peripheral]) return;
    if (!error) for (CBService *service in peripheral.services) if ([service.UUID isEqual:infoService()]) {
        [peripheral discoverCharacteristics:@[pnpID()] forService:service];
        return;
    }
    [self finishFailedRead:error != nil];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    if (![self owns:peripheral]) return;
    if (!error && [service.UUID isEqual:infoService()]) for (CBCharacteristic *c in service.characteristics)
        if ([c.UUID isEqual:pnpID()]) {
            _requested = c;
            [peripheral readValueForCharacteristic:c];
            return;
        }
    [self finishFailedRead:error != nil];
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)pnp error:(NSError *)error {
    if (![self owns:peripheral] || pnp != _requested) return;
    if (error) { [self finishFailedRead:retryableReadError(error)]; return; }
    NSData *value = pnp.value;
    const uint8_t *b = value.bytes;
    if (![pnp.service.UUID isEqual:infoService()] || ![pnp.UUID isEqual:pnpID()] ||
        value.length != 7 || (b[0] != 1 && b[0] != 2)) { [self finishFailedRead:NO]; return; }
    // Empty is an affirmative non-Apple answer; an unrecognized Apple product is inconclusive.
    NSString *symbol = @"";
    NSUInteger vendor = b[1] | b[2] << 8;
    if (b[0] == 1 && vendor == 0x004C) {
        _product = @(b[3] | b[4] << 8);
        symbol = SGRPlayerBluetoothProductSymbol(_product.unsignedIntegerValue);
    }
    // Apple by its USB vendor ID: no Bluetooth product ID to read, and not a non-Apple answer either.
    else if (b[0] == 2 && vendor == 0x05AC) symbol = nil;
    if (!symbol.length) {
        if (symbol && _candidates == 1) [self commitSymbol:nil];
        [self finishFailedRead:NO];
        return;
    }
    if (_symbol && ![_symbol isEqual:symbol]) {
        [self finishFailedRead:NO];
        [NSNotificationCenter.defaultCenter postNotificationName:SGRAppleProductChangedNotification object:nil];
        return;
    }
    _symbol = symbol;
    [self endConnection];
    [self readNext];
}
@end

void SGRAppleProductsStop(void) {
    [activeRead cancel];
    @synchronized (SGRProductRead.class) {
        activeSymbol = nil;
    }
}

void SGRAppleProductsSelect(NSString *name, NSString *uid, NSUInteger epoch, BOOL visible) {
    if (activeEpoch != epoch || ![activeUID isEqual:uid]) {
        SGRAppleProductsStop();
        retrySpent = NO;
        @synchronized (SGRProductRead.class) {
            activeEpoch = epoch;
            activeUID = [uid copy];
        }
    }
    if (visible && uid.length && !activeRead && epoch == SGRAppleProductsEpoch() && !SGRAppleProductsTerminal(epoch)) {
        NSString *normalized = accessoryName(name);
        if (!normalized.length) return;
        activeRead = [SGRProductRead new];
        activeStart = NSProcessInfo.processInfo.systemUptime;
        activeEnded = NO;
        [activeRead startNamed:normalized];
    }
}

NSTimeInterval SGRAppleProductHold(NSString *uid) {
    // A read that ended without a product (two answers that disagree, an unknown one) holds nothing more.
    if (!activeRead || activeSymbol || activeEnded || activeEpoch != SGRAppleProductsEpoch() || ![activeUID isEqual:uid] ||
        SGRAppleKnownProductSymbol(uid)) return 0;
    return MAX(0, kFirstSightHold - (NSProcessInfo.processInfo.systemUptime - activeStart));
}
