// A lyric-free breathing clip of an already rendered selected background. The historical Fluid entry
// points share SGLyricsClip's CPU drawing/encoder at a capped raster and 30 fps; no separate moving-blur
// renderer remains.
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>

static const int32_t SGFluidClipFPS = 30;
static const CGFloat SGFluidClipMaxWidthPixels = 576;

// An exact 3:4 size for the lyric-free backdrop clip, capped at SGFluidClipMaxWidthPixels.
CGSize SGFluidClipSize(CGFloat pixels);
// The first frame. `cover` is an already styled backdrop, not the raw album image.
CGImageRef SGFluidClipFrame(CGImageRef cover, CGSize size) CF_RETURNS_RETAINED;
// Writes a seamless 4 s / 30 fps breathing loop as H.264, replacing `file` only after completion.
// `current`, if supplied, is checked between encoder frames; NO cancels without publishing.
// NULL backdrop returns NO.
BOOL SGFluidClipWrite(NSURL *file, CGImageRef cover, CGSize size, BOOL (^current)(void));
