#import "SGAlbumCovers.h"
#import "SGMotionCatalog.h"
#import "SGMotionTicket.h"
#import <AVFoundation/AVFoundation.h>
#import <sys/stat.h>

@interface SGLocalFrameRead : NSObject
@property (atomic, strong) NSURL *file;
@property (atomic) BOOL cancelled;
- (void)cancel;
- (BOOL)videoSamples:(NSURL *)file minimum:(CMItemCount)minimum;
@end

@implementation SGLocalFrameRead {
    AVAssetReader *_reader;
}
- (void)stopReader {
    AVAssetReader *reader;
    @synchronized (self) { reader = _reader; _reader = nil; }
    [reader cancelReading];
}
- (void)cancel {
    self.cancelled = YES;
    self.file = nil;
    // The validation queue may be inside copyNextSampleBuffer.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [self stopReader]; });
}
- (BOOL)videoSamples:(NSURL *)file minimum:(CMItemCount)minimum {
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:file options:nil];
    if (!asset.playable) return NO;
    AVAssetTrack *video = [asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
    if (!video || !reader) return NO;
    AVAssetReaderTrackOutput *samples = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:video
        outputSettings:@{(id)kCVPixelBufferPixelFormatTypeKey:@(kCVPixelFormatType_32BGRA)}];
    samples.alwaysCopiesSampleData = NO;
    if (![reader canAddOutput:samples]) return NO;
    [reader addOutput:samples];
    @synchronized (self) {
        if (self.cancelled || ![reader startReading]) return NO;
        _reader = reader;
    }
    CMItemCount count = 0;
    while (count < minimum && !self.cancelled) {
        CMSampleBufferRef sample = [samples copyNextSampleBuffer];
        if (!sample) break;
        if (CMSampleBufferGetImageBuffer(sample)) count++;
        CFRelease(sample);
    }
    [self stopReader];
    return count >= minimum;
}
@end

static void validate(SGMotionTicket *ticket, NSURL *file, NSString *revision, void (^done)(NSURL *)) {
    static dispatch_queue_t queue;
    static NSCache *imports;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("retrine.cover.frames", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
        imports = [NSCache new];
    });
    SGLocalFrameRead *read = [SGLocalFrameRead new];
    read.file = file;
    ticket.onCancel = ^{ [read cancel]; };
    dispatch_async(queue, ^{ @autoreleasepool {
        NSURL *lease = read.file;
        if (!lease || read.cancelled) return;
        struct stat st;
        BOOL playable = !lstat(lease.fileSystemRepresentation, &st) && S_ISREG(st.st_mode);
        if (playable) {
            NSNumber *known = revision ? [imports objectForKey:revision] : nil;
            playable = known ? known.boolValue : [read videoSamples:lease minimum:revision ? 2 : 1];
            if (read.cancelled) return;
            if (revision && !known) [imports setObject:@(playable) forKey:revision];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            ticket.onCancel = nil;
            if (!ticket.cancelled) done(playable ? read.file : nil);
        });
    } });
}

static SGMotionTicket *peekVideo(NSURL *address, void (^done)(NSURL *)) {
    SGMotionTicket *ticket = [SGMotionTicket new];
    ticket.child = SGMotionPeekFile(address, ^(NSURL *file) {
        if (file) validate(ticket, file, nil, done);
        else done(nil);
    });
    return ticket;
}

SGMotionTicket *SGAlbumCoverPeek(NSString *uri, NSURL *trackAddress, void (^done)(SGLocalCoverResult, NSURL *)) {
    NSDictionary *record = SGAlbumCoverPeekRecord(uri);
    NSNumber *generation = SGAlbumCoverGeneration(uri);
    SGLocalCoverResult miss = record ? SGLocalCoverSelectedUnavailable : SGLocalCoverAutomatic;
    void (^deliver)(NSURL *) = ^(NSURL *file) {
        NSNumber *now = SGAlbumCoverGeneration(uri);
        BOOL current = generation == now || [generation isEqual:now];
        if (!current) done(SGAlbumCoverPeekRecord(uri) ? SGLocalCoverSelectedUnavailable : SGLocalCoverAutomatic, nil);
        else done(file ? SGLocalCoverPlayable : miss, file);
    };
    if (!record || [record[@"kind"] isEqual:@"edition"]) {
        NSURL *remote = SGMotionCachedAlbumAddress(uri, record, SGMotionPixels());
        if (!record && trackAddress && ![trackAddress isEqual:remote]) {
            SGMotionTicket *ticket = [SGMotionTicket new];
            ticket.child = peekVideo(trackAddress, ^(NSURL *file) {
                if (file || !remote || SGAlbumCoverPeekRecord(uri)) deliver(file);
                else ticket.child = peekVideo(remote, deliver);
            });
            return ticket;
        }
        if (remote) return peekVideo(remote, deliver);
    }
    SGMotionTicket *ticket = [SGMotionTicket new];
    NSString *revision = record[@"revision"];
    NSURL *file = revision ? SGAlbumCoverPinImport(uri) : nil;
    if (file) {
        validate(ticket, file, revision, deliver);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{ if (!ticket.cancelled) deliver(nil); });
    }
    return ticket;
}
