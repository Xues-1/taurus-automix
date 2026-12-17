#import "SLBatchDownloader.h"
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "SLDownloadToast.h"
#import "SLDownloadsPage.h"
#import "SGLosslessStore.h"
#import "SLSoulseek.h"
#import "SLSoulseekAccountPage.h"

static const NSUInteger kMaxBatchTracks = 200;
static const NSTimeInterval kQueueWaitTimeout = 45.0;
static const NSTimeInterval kTransferStallTimeout = 25.0;
static const NSTimeInterval kTotalTrackTimeout = 120.0;

@interface SLBatchDownloader ()
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *queue;
@property (nonatomic, strong) NSMutableArray<NSDictionary<NSString *, NSString *> *> *skippedItems;
@property (nonatomic, assign) NSUInteger currentIndex;
@property (nonatomic, assign) NSUInteger downloadedCount;
@property (nonatomic, assign) NSUInteger alreadySavedCount;
@property (nonatomic, assign) BOOL running;
@property (nonatomic, assign) uint64_t stepToken;
@property (nonatomic, assign) BOOL stepSettled;
@property (nonatomic, assign) BOOL transferStarted;
@property (nonatomic, assign) double lastFraction;
@property (nonatomic, strong, nullable) NSOperation *currentOperation;
@property (nonatomic, strong, nullable) SLDownloadToast *toast;
@property (nonatomic, strong, nullable) NSTimer *searchTimer;
@property (nonatomic, strong, nullable) NSTimer *stallTimer;
@property (nonatomic, strong, nullable) NSTimer *hardCapTimer;
@end

@implementation SLBatchDownloader

+ (instancetype)shared {
    static SLBatchDownloader *instance;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        instance = [SLBatchDownloader new];
    });
    return instance;
}

- (BOOL)isRunning {
    return self.running;
}

- (NSString *)progressSummary {
    if (!self.running || !self.queue.count) return nil;
    NSUInteger shown = MIN(self.currentIndex + 1, self.queue.count);
    return [NSString stringWithFormat:@"%lu/%lu · %lu saved · %lu skipped",
        (unsigned long)shown, (unsigned long)self.queue.count,
        (unsigned long)self.downloadedCount, (unsigned long)self.skippedItems.count];
}

- (void)invalidateTimers {
    [self.searchTimer invalidate];
    self.searchTimer = nil;
    [self.stallTimer invalidate];
    self.stallTimer = nil;
    [self.hardCapTimer invalidate];
    self.hardCapTimer = nil;
}

- (void)startWithTracks:(NSArray<NSDictionary *> *)tracks {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self startWithTracks:tracks]; });
        return;
    }
    if (self.running) return;

    NSMutableArray<NSDictionary *> *filtered = [NSMutableArray array];
    NSMutableSet<NSString *> *seenURIs = [NSMutableSet set];
    for (NSDictionary *item in tracks) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        NSString *uri = [item[@"uri"] isKindOfClass:NSString.class] ? item[@"uri"] : nil;
        NSString *title = [item[@"title"] isKindOfClass:NSString.class] ? item[@"title"] : nil;
        if (![uri hasPrefix:@"spotify:track:"] || !title.length) continue;
        if ([seenURIs containsObject:uri]) continue;
        [seenURIs addObject:uri];
        [filtered addObject:item];
        if (filtered.count >= kMaxBatchTracks) break;
    }

    if (!filtered.count) {
        [SLDownloadToast showNoticeWithTitle:@"Batch download"
                                     message:@"No eligible Spotify tracks found in queue."
                                      failed:YES
                                         tap:nil];
        return;
    }

    self.queue = filtered;
    self.skippedItems = [NSMutableArray array];
    self.currentIndex = 0;
    self.downloadedCount = 0;
    self.alreadySavedCount = 0;
    self.running = YES;
    self.stepToken++;
    self.stepSettled = NO;

    NSDictionary *first = filtered.firstObject;
    SLDownloadToast *toast = [SLDownloadToast showForTitle:(first[@"title"] ?: @"Queue") artist:nil];
    __weak typeof(self) weakSelf = self;
    toast.onCancel = ^{
        [weakSelf cancelFromToast:YES];
    };
    self.toast = toast;

    [self processNext];
}

- (void)cancel {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self cancel]; });
        return;
    }
    [self cancelFromToast:NO];
}

- (void)cancelFromToast:(BOOL)fromToast {
    if (!self.running) return;
    self.running = NO;
    self.stepToken++;
    self.stepSettled = YES;
    [self invalidateTimers];
    [self.currentOperation cancel];
    self.currentOperation = nil;
    if (!fromToast) {
        self.toast.onCancel = nil;
        [self.toast dismiss];
    }
    self.toast = nil;
    [SLDownloadToast showNoticeWithTitle:@"Batch download cancelled"
                                 message:[NSString stringWithFormat:@"%lu downloaded · %lu already saved · %lu skipped",
                                     (unsigned long)self.downloadedCount,
                                     (unsigned long)self.alreadySavedCount,
                                     (unsigned long)self.skippedItems.count]
                                  failed:NO
                                     tap:^{ SLOpenDownloads(); }];
}

- (void)processNext {
    if (!self.running) return;
    [self invalidateTimers];

    if (self.currentIndex >= self.queue.count) {
        [self finishBatch];
        return;
    }

    NSDictionary *item = self.queue[self.currentIndex];
    NSString *title = item[@"title"] ?: @"Track";
    NSString *artist = [item[@"artist"] isKindOfClass:NSString.class] ? item[@"artist"] : nil;
    NSString *album = [item[@"album"] isKindOfClass:NSString.class] ? item[@"album"] : nil;
    NSString *uri = item[@"uri"];
    double duration = [item[@"duration"] respondsToSelector:@selector(doubleValue)] ? [item[@"duration"] doubleValue] : 0;

    NSString *header = [NSString stringWithFormat:@"[%lu/%lu · %lu skipped] %@",
        (unsigned long)(self.currentIndex + 1), (unsigned long)self.queue.count,
        (unsigned long)self.skippedItems.count, title];

    if (SGLosslessStoreHas(uri, title)) {
        self.alreadySavedCount++;
        [self.toast updateHeaderTitle:header status:@"Already saved · advancing"];
        self.currentIndex++;
        dispatch_async(dispatch_get_main_queue(), ^{ [self processNext]; });
        return;
    }

    [self.toast updateHeaderTitle:header status:@"Searching Soulseek…"];

    self.stepToken++;
    uint64_t token = self.stepToken;
    self.stepSettled = NO;
    self.transferStarted = NO;
    self.lastFraction = -1.0;

    __weak typeof(self) weakSelf = self;
    self.searchTimer = [NSTimer scheduledTimerWithTimeInterval:kQueueWaitTimeout repeats:NO block:^(NSTimer *timer) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.running || strongSelf.stepToken != token || strongSelf.stepSettled) return;
        if (!strongSelf.transferStarted) {
            [strongSelf skipCurrentWithToken:token title:title reason:@"Timed out waiting for peer"];
        }
    }];
    self.hardCapTimer = [NSTimer scheduledTimerWithTimeInterval:kTotalTrackTimeout repeats:NO block:^(NSTimer *timer) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.running || strongSelf.stepToken != token || strongSelf.stepSettled) return;
        [strongSelf skipCurrentWithToken:token title:title reason:@"Transfer stalled"];
    }];

    NSOperation *op = SLDownloadLossless(title, artist, duration, ^(SLDownloadPhase phase, double fraction, NSString *source) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.running || strongSelf.stepToken != token || strongSelf.stepSettled) return;
        [strongSelf.toast updatePhase:phase fraction:fraction source:source];
        if (phase == SLProgressTransferring) {
            if (!strongSelf.transferStarted) {
                strongSelf.transferStarted = YES;
                [strongSelf.searchTimer invalidate];
                strongSelf.searchTimer = nil;
            }
            if (fraction > strongSelf.lastFraction + 0.0001 || strongSelf.lastFraction < 0) {
                strongSelf.lastFraction = fraction;
                [strongSelf resetStallTimerForToken:token title:title];
            }
        }
    }, ^(NSURL *path, NSString *error) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.running || strongSelf.stepToken != token || strongSelf.stepSettled) return;
        strongSelf.stepSettled = YES;
        [strongSelf invalidateTimers];
        strongSelf.currentOperation = nil;

        if (!path && !error) {
            return;
        }
        if (!path) {
            BOOL account = [error hasPrefix:@"Add your Soulseek account"] || [error hasPrefix:@"Wrong Soulseek password"];
            if (account) {
                [strongSelf abortForAccountError:error];
                return;
            }
            NSString *reason = error.length ? error : @"No lossless match";
            [strongSelf.skippedItems addObject:@{@"title": title, @"reason": reason}];
            [strongSelf.toast updateHeaderTitle:header status:[NSString stringWithFormat:@"Skipped · %@", title]];
            strongSelf.currentIndex++;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                if (strongSelf.running) [strongSelf processNext];
            });
            return;
        }

        NSString *fileName = path.lastPathComponent;
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        info[@"title"] = title;
        if (artist.length) info[@"artist"] = artist;
        if (album.length) info[@"album"] = album;
        if (uri.length) info[@"uri"] = uri;
        if (duration > 0) info[@"duration"] = @(duration);
        SGLosslessStoreSetInfo(fileName, info);
        SGLosslessStoreRemember(uri, path.path);

        strongSelf.downloadedCount++;
        strongSelf.currentIndex++;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (strongSelf.running) [strongSelf processNext];
        });
    });

    self.currentOperation = op;
    self.toast.operation = op;
    if (!op) {
        [self skipCurrentWithToken:token title:title reason:@"Failed to start download"];
    }
}

- (void)resetStallTimerForToken:(uint64_t)token title:(NSString *)title {
    [self.stallTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.stallTimer = [NSTimer scheduledTimerWithTimeInterval:kTransferStallTimeout repeats:NO block:^(NSTimer *timer) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.running || strongSelf.stepToken != token || strongSelf.stepSettled) return;
        [strongSelf skipCurrentWithToken:token title:title reason:@"Transfer stalled"];
    }];
}

- (void)skipCurrentWithToken:(uint64_t)token title:(NSString *)title reason:(NSString *)reason {
    if (!self.running || self.stepToken != token || self.stepSettled) return;
    self.stepSettled = YES;
    [self invalidateTimers];
    [self.currentOperation cancel];
    self.currentOperation = nil;
    [self.skippedItems addObject:@{@"title": title ?: @"Track", @"reason": reason ?: @"Skipped"}];
    [self.toast updateHeaderTitle:[NSString stringWithFormat:@"[%lu/%lu · %lu skipped] %@",
        (unsigned long)(self.currentIndex + 1), (unsigned long)self.queue.count,
        (unsigned long)self.skippedItems.count, title ?: @"Track"]
                           status:[NSString stringWithFormat:@"Skipped · %@", title ?: @"Track"]];
    self.currentIndex++;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (weakSelf.running) [weakSelf processNext];
    });
}

- (void)abortForAccountError:(NSString *)error {
    self.running = NO;
    self.stepToken++;
    self.stepSettled = YES;
    [self invalidateTimers];
    [self.currentOperation cancel];
    self.currentOperation = nil;
    self.toast.onCancel = nil;
    [self.toast finishWithTitle:@"Soulseek login required"
                        message:error
                         failed:YES
                            tap:^{ SLOpenSoulseekAccount(); }];
    self.toast = nil;
}

- (void)finishBatch {
    self.running = NO;
    self.stepToken++;
    self.stepSettled = YES;
    [self invalidateTimers];
    self.currentOperation = nil;

    NSArray<NSDictionary<NSString *, NSString *> *> *skipped = [self.skippedItems copy];
    NSString *summary = skipped.count
        ? [NSString stringWithFormat:@"%lu downloaded · %lu already saved · %lu skipped (tap for details)",
            (unsigned long)self.downloadedCount,
            (unsigned long)self.alreadySavedCount,
            (unsigned long)skipped.count]
        : [NSString stringWithFormat:@"%lu downloaded · %lu already saved · 0 skipped",
            (unsigned long)self.downloadedCount,
            (unsigned long)self.alreadySavedCount];

    self.toast.onCancel = nil;
    [self.toast finishWithTitle:@"Queue download complete"
                        message:summary
                         failed:NO
                            tap:^{
        if (!skipped.count) {
            SLOpenDownloads();
            return;
        }
        [self presentSkippedAlert:skipped];
    }];
    self.toast = nil;
}

- (void)presentSkippedAlert:(NSArray<NSDictionary<NSString *, NSString *> *> *)skipped {
    NSMutableString *body = [NSMutableString string];
    NSUInteger limit = MIN(skipped.count, (NSUInteger)25);
    for (NSUInteger i = 0; i < limit; i++) {
        NSDictionary *entry = skipped[i];
        [body appendFormat:@"• %@ — %@\n", entry[@"title"] ?: @"Track", entry[@"reason"] ?: @"Skipped"];
    }
    if (skipped.count > limit) {
        [body appendFormat:@"…and %lu more", (unsigned long)(skipped.count - limit)];
    }

    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"Skipped Tracks"
                                                                   message:body
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"Open Downloads" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        SLOpenDownloads();
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);

    UIViewController *top = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *w in ((UIWindowScene *)scene).windows) {
            if (w.isKeyWindow) { top = w.rootViewController; break; }
        }
        if (top) break;
    }
    while (top.presentedViewController) top = top.presentedViewController;
    [top presentViewController:alert animated:YES completion:nil];
}

@end
