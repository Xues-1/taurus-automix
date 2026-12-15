#import <Foundation/Foundation.h>

// Main thread: only the selected local Bluetooth output may own a read.
// Invalidate on the notification's posting thread, before handing route selection to main.
void SGRAppleProductsInvalidate(void);
NSUInteger SGRAppleProductsEpoch(void);
BOOL SGRAppleProductsTerminal(NSUInteger epoch);
void SGRAppleProductsSelect(NSString *name, NSString *uid, NSUInteger epoch, BOOL visible);
void SGRAppleProductsStop(void);
// Cache only; safe on lookup workers. This route epoch's read.
NSString *SGRAppleProductSymbolForUID(NSString *uid);
// The product last read from this output in any epoch or launch (a port UID names one accessory); safe on lookup
// workers. Each visible read checks it again: a known Apple product replaces it, a non-Apple answer from the only
// accessory of that name removes only a learned product. Inconclusive reads preserve both learned and manual entries.
NSString *SGRAppleKnownProductSymbol(NSString *uid);
// Main thread. Seconds left, at most 1.5, while this epoch's first read of an output with no drawable stored product runs: the
// footer holds the neutral glyph that long instead of the generic speaker. 0 when there is nothing to wait for.
NSTimeInterval SGRAppleProductHold(NSString *uid);
// The stored product ID of this output, read or named by the person; nil when there is none.
NSNumber *SGRAppleKnownProduct(NSString *uid);
// Main thread. The model a person names for an output iOS does not identify to apps (AirPods 2 and older answer no
// Bluetooth LE read); nil forgets it. A later Bluetooth LE answer from the output still replaces it.
void SGRAppleProductChoose(NSString *uid, NSNumber *product);
BOOL SGRAppleProductChooseForEpoch(NSString *uid, NSNumber *product, NSUInteger epoch);
// On main: the resolved symbol, or nil when Bluetooth can no longer identify a product.
extern NSNotificationName const SGRAppleProductChangedNotification;
// A previously powered-on central lost its state. Visible consumers must select the current route again.
extern NSNotificationName const SGRAppleProductResetNotification;
