#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

BOOL SGCoverEncode(NSURL *source, UTType *type, NSURL *output, CGFloat pixels, NSProgress *progress, NSError **error);
BOOL SGCoverPlayable(NSURL *file);
enum { SGCoverStillMaxPixels = 640 };
BOOL SGCoverWriteStill(NSURL *picture, NSURL *movie, NSURL *output, NSError **error);
