#import "SGCoverMedia.h"
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>

static const int stillSeconds = 3, movieSeconds = 30;
static NSError *invalid(void) { return [NSError errorWithDomain:AVFoundationErrorDomain code:AVErrorFileFormatNotRecognized userInfo:nil]; }

BOOL SGCoverPlayable(NSURL *file) {
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:file options:nil];
    if (!asset.playable || !(CMTimeGetSeconds(asset.duration) > 0)) return NO;
    AVAssetImageGenerator *generator = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
    generator.maximumSize = CGSizeMake(160, 320);
    CGImageRef first = [generator copyCGImageAtTime:kCMTimeZero actualTime:NULL error:nil];
    if (!first) return NO;
    CGImageRelease(first);
    return YES;
}

static CGSize fit(CGSize size, CGFloat pixels) {
    if (!(size.width > 0 && size.height > 0 && pixels >= 2)) return CGSizeZero;
    CGFloat scale = MIN(1, MIN(pixels / size.width, 2 * pixels / size.height));
    return CGSizeMake(MAX(2, 2 * round(size.width * scale / 2)), MAX(2, 2 * round(size.height * scale / 2)));
}
static id thumbnail(NSURL *url, CGFloat pixels) {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return nil;
    NSDictionary *options = @{(id)kCGImageSourceCreateThumbnailFromImageAlways:@YES,
                              (id)kCGImageSourceCreateThumbnailWithTransform:@YES,
                              (id)kCGImageSourceThumbnailMaxPixelSize:@(2 * pixels)};
    id image = CFBridgingRelease(CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options));
    CFRelease(source);
    return image;
}
BOOL SGCoverWriteStill(NSURL *picture, NSURL *movie, NSURL *output, NSError **error) {
    id frame = picture ? thumbnail(picture, SGCoverStillMaxPixels) : nil;
    if (!frame) {
        AVAssetImageGenerator *generator = [AVAssetImageGenerator assetImageGeneratorWithAsset:[AVURLAsset URLAssetWithURL:movie options:nil]];
        generator.appliesPreferredTrackTransform = YES;
        generator.maximumSize = CGSizeMake(2 * SGCoverStillMaxPixels, 2 * SGCoverStillMaxPixels);
        frame = CFBridgingRelease([generator copyCGImageAtTime:kCMTimeZero actualTime:NULL error:error]);
    }
    if (!frame) return NO;
    CGImageRef cg = (__bridge CGImageRef)frame;
    size_t w = CGImageGetWidth(cg), h = CGImageGetHeight(cg), crop = MIN(w, h), side = MIN(crop, SGCoverStillMaxPixels);
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, side, side, 8, 0, rgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(rgb);
    CGImageRef square = CGImageCreateWithImageInRect(cg, CGRectMake((w-crop)/2, (h-crop)/2, crop, crop));
    if (ctx && square) CGContextDrawImage(ctx, CGRectMake(0, 0, side, side), square);
    CGImageRef pixels = ctx && square ? CGBitmapContextCreateImage(ctx) : NULL;
    CGImageRelease(square);
    CGContextRelease(ctx);
    NSURL *partial = [output URLByAppendingPathExtension:@"partial"];
    NSMutableData *jpeg = [NSMutableData data];
    CGImageDestinationRef dst = pixels ? CGImageDestinationCreateWithData((__bridge CFMutableDataRef)jpeg, (__bridge CFStringRef)UTTypeJPEG.identifier, 1, NULL) : NULL;
    if (dst) CGImageDestinationAddImage(dst, pixels, NULL);
    BOOL ok = dst && CGImageDestinationFinalize(dst);
    if (dst) CFRelease(dst);
    CGImageRelease(pixels);
    if (!ok) { if (error) *error = invalid(); return NO; }
    if (![jpeg writeToURL:partial options:NSDataWritingWithoutOverwriting error:error]) return NO;
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)partial, NULL);
    NSDictionary *decode = @{(id)kCGImageSourceShouldCacheImmediately:@YES};
    CGImageRef check = src && [(__bridge NSString *)CGImageSourceGetType(src) isEqual:UTTypeJPEG.identifier]
        ? CGImageSourceCreateImageAtIndex(src, 0, (__bridge CFDictionaryRef)decode) : NULL;
    ok = check && CGImageGetWidth(check) == side && CGImageGetHeight(check) == side &&
         CGImageSourceGetStatusAtIndex(src, 0) == kCGImageStatusComplete;
    CGImageRelease(check);
    if (src) CFRelease(src);
    if (!ok && error) *error = invalid();
    if (ok) ok = [NSFileManager.defaultManager moveItemAtURL:partial toURL:output error:error];
    if (!ok) [NSFileManager.defaultManager removeItemAtURL:partial error:nil];
    return ok;
}

static BOOL appendStill(CGImageRef image, AVAssetWriterInput *input, CGSize size) {
    CVPixelBufferRef pixel = NULL;
    NSDictionary *attributes = @{(id)kCVPixelBufferCGBitmapContextCompatibilityKey:@YES, (id)kCVPixelBufferIOSurfacePropertiesKey:@{}};
    if (CVPixelBufferCreate(NULL, size.width, size.height, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attributes, &pixel) != kCVReturnSuccess) return NO;
    CVPixelBufferLockBaseAddress(pixel, 0);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceITUR_709);
    CGContextRef context = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(pixel), size.width, size.height, 8,
        CVPixelBufferGetBytesPerRow(pixel), space, kCGBitmapByteOrder32Little | kCGImageAlphaNoneSkipFirst);
    CGColorSpaceRelease(space);
    if (context) {
        CGRect bounds = {CGPointZero, size};
        CGContextSetGrayFillColor(context, 0, 1);
        CGContextFillRect(context, bounds);
        CGContextDrawImage(context, bounds, image);
        CGContextRelease(context);
    }
    CVPixelBufferUnlockBaseAddress(pixel, 0);
    CMVideoFormatDescriptionRef format = NULL;
    CMSampleBufferRef sample = NULL;
    CMSampleTimingInfo timing = {CMTimeMake(stillSeconds, 1), kCMTimeZero, kCMTimeInvalid};
    BOOL ok = context && !CMVideoFormatDescriptionCreateForImageBuffer(NULL, pixel, &format) &&
        !CMSampleBufferCreateReadyWithImageBuffer(NULL, pixel, format, &timing, &sample) && [input appendSampleBuffer:sample];
    if (sample) CFRelease(sample);
    if (format) CFRelease(format);
    CVPixelBufferRelease(pixel);
    return ok;
}

@interface SGCoverWriterObserver : NSObject
@property (copy) dispatch_block_t stop;
@end
@implementation SGCoverWriterObserver
- (void)observeValueForKeyPath:(NSString *)key ofObject:(AVAssetWriter *)writer change:(NSDictionary *)change context:(void *)context {
    if (writer.status == AVAssetWriterStatusFailed) self.stop();
}
@end

BOOL SGCoverEncode(NSURL *source, UTType *type, NSURL *output, CGFloat pixels, NSProgress *progress, NSError **error) {
    if (error) *error = invalid();
    if (progress.cancelled) return NO;
    pixels = 2 * floor(pixels / 2);
    BOOL image = [type conformsToType:UTTypeImage];
    id picture = image ? thumbnail(source, pixels) : nil;
    AVAssetReader *reader = nil;
    AVAssetReaderVideoCompositionOutput *frames = nil;
    CGSize size;
    CMTime duration;
    if (image) {
        if (!picture) return NO;
        CGImageRef cg = (__bridge CGImageRef)picture;
        size = fit(CGSizeMake(CGImageGetWidth(cg), CGImageGetHeight(cg)), pixels);
        duration = CMTimeMake(stillSeconds, 1);
    } else {
        NSDictionary *options = nil;
        if (@available(iOS 17, *)) {
            if (![[UTType typeWithFilenameExtension:source.pathExtension] conformsToType:UTTypeMovie])
                options = @{AVURLAssetOverrideMIMETypeKey:type.preferredMIMEType ?: UTTypeQuickTimeMovie.preferredMIMEType};
        }
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:source options:options];
        AVAssetTrack *track = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
        if (!track || !CMTIME_IS_NUMERIC(asset.duration) || CMTimeCompare(asset.duration, kCMTimeZero) <= 0) return NO;
        duration = CMTimeMinimum(asset.duration, CMTimeMake(movieSeconds, 1));
        CGRect upright = CGRectApplyAffineTransform((CGRect){CGPointZero, track.naturalSize}, track.preferredTransform);
        size = fit(upright.size, pixels);
        if (CGSizeEqualToSize(size, CGSizeZero)) return NO;
        AVMutableVideoComposition *composition = [AVMutableVideoComposition videoComposition];
        composition.renderSize = size;
        composition.frameDuration = CMTimeMake(1, 30);
        composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2;
        composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2;
        composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2;
        AVMutableVideoCompositionLayerInstruction *layer = [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:track];
        CGAffineTransform turn = CGAffineTransformConcat(track.preferredTransform, CGAffineTransformMakeTranslation(-upright.origin.x, -upright.origin.y));
        [layer setTransform:CGAffineTransformConcat(turn, CGAffineTransformMakeScale(size.width / upright.size.width, size.height / upright.size.height)) atTime:kCMTimeZero];
        AVMutableVideoCompositionInstruction *instruction = [AVMutableVideoCompositionInstruction videoCompositionInstruction];
        instruction.timeRange = CMTimeRangeMake(kCMTimeZero, duration);
        instruction.layerInstructions = @[layer];
        composition.instructions = @[instruction];
        frames = [AVAssetReaderVideoCompositionOutput assetReaderVideoCompositionOutputWithVideoTracks:@[track] videoSettings:@{
            (id)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)}];
        frames.videoComposition = composition;
        reader = [AVAssetReader assetReaderWithAsset:asset error:error];
        reader.timeRange = instruction.timeRange;
        if (![reader canAddOutput:frames]) return NO;
        [reader addOutput:frames];
        if (![reader startReading]) return NO;
    }
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:output fileType:AVFileTypeMPEG4 error:error];
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{
        AVVideoCodecKey:AVVideoCodecTypeH264, AVVideoWidthKey:@(size.width), AVVideoHeightKey:@(size.height),
        AVVideoColorPropertiesKey:@{AVVideoColorPrimariesKey:AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey:AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey:AVVideoYCbCrMatrix_ITU_R_709_2}}];
    if (![writer canAddInput:input]) return NO;
    [writer addInput:input];
    if (![writer startWriting]) return NO;
    [writer startSessionAtSourceTime:kCMTimeZero];
    dispatch_queue_t pump = dispatch_queue_create("app.retrine.cover.writer", DISPATCH_QUEUE_SERIAL);
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    __block BOOL ending = NO;
    void (^end)(BOOL) = ^(BOOL ok) {
        if (ending) return;
        ending = YES;
        if (ok) {
            [writer endSessionAtSourceTime:duration];
            [input markAsFinished];
            [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(finished); }];
        } else {
            [reader cancelReading];
            if (writer.status == AVAssetWriterStatusWriting) [writer cancelWriting];
            dispatch_semaphore_signal(finished);
        }
    };
    SGCoverWriterObserver *observer = [SGCoverWriterObserver new];
    observer.stop = ^{ dispatch_async(pump, ^{ end(NO); }); };
    progress.cancellationHandler = observer.stop;
    [writer addObserver:observer forKeyPath:@"status" options:NSKeyValueObservingOptionInitial context:NULL];
    __block id pending = nil;
    [input requestMediaDataWhenReadyOnQueue:pump usingBlock:^{
        while (!ending && input.readyForMoreMediaData) @autoreleasepool {
            if (progress.cancelled) { end(NO); break; }
            if (picture) { end(appendStill((__bridge CGImageRef)picture, input, size)); break; }
            id current = pending ?: CFBridgingRelease([frames copyNextSampleBuffer]);
            if (!current) { end(NO); break; }
            pending = CFBridgingRelease([frames copyNextSampleBuffer]);
            CMSampleBufferRef sample = (__bridge CMSampleBufferRef)current;
            CMTime start = CMSampleBufferGetPresentationTimeStamp(sample);
            CMTime next = pending ? CMSampleBufferGetPresentationTimeStamp((__bridge CMSampleBufferRef)pending) : duration;
            // Composited samples can have no duration. In particular a one-frame video
            // otherwise takes the encoder's default 1/15 second instead of its whole interval.
            CMSampleTimingInfo timing = {CMTimeSubtract(next, start), start, kCMTimeInvalid};
            CMSampleBufferRef timed = NULL;
            BOOL ok = !CMSampleBufferCreateCopyWithNewTiming(NULL, sample, 1, &timing, &timed) && [input appendSampleBuffer:timed];
            if (timed) CFRelease(timed);
            progress.completedUnitCount = 98 * CMTimeGetSeconds(start) / CMTimeGetSeconds(duration);
            if (!ok || !pending) end(ok && reader.status == AVAssetReaderStatusCompleted);
        }
    }];
    dispatch_semaphore_wait(finished, DISPATCH_TIME_FOREVER);
    [writer removeObserver:observer forKeyPath:@"status"];
    progress.cancellationHandler = nil;
    AVURLAsset *result = [AVURLAsset URLAssetWithURL:output options:nil];
    AVAssetTrack *video = [result tracksWithMediaType:AVMediaTypeVideo].firstObject;
    CMFormatDescriptionRef format = (__bridge CMFormatDescriptionRef)video.formatDescriptions.firstObject;
    CMTime actual = video.timeRange.duration;
    if (writer.status == AVAssetWriterStatusCompleted && !progress.cancelled && format &&
        CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264 &&
        ![result tracksWithMediaType:AVMediaTypeAudio].count && CGSizeEqualToSize(size, video.naturalSize) &&
        CGAffineTransformIsIdentity(video.preferredTransform) && CMTIME_IS_NUMERIC(actual) &&
        CMTimeCompare(CMTimeAbsoluteValue(CMTimeSubtract(actual, duration)), CMTimeMake(1, actual.timescale)) <= 0 && SGCoverPlayable(output)) {
        if (error) *error = nil;
        return YES;
    }
    if (error) *error = writer.error ?: reader.error ?: invalid();
    return NO;
}
