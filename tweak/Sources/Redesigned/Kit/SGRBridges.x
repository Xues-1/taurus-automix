// The Kit's bridge into Spotify: the now playing artwork. The player's state, its open and close and
// links are Shared's (Shared/Player/PlayerState.h, Shared/Player/PlayerEvents.h,
// Shared/Navigation/Links.h). SGRBridges.h names the hook and why it is the one.
#import "Core/SGCore.h"
#import "Shared/LocalFiles/LocalFiles.h"
#if __has_include("Shared/AnimatedArtwork/SGAlbumCovers.h")
#import "Shared/AnimatedArtwork/SGAlbumCovers.h"
#define SGR_HAS_ALBUM_COVERS 1
#else
#define SGR_HAS_ALBUM_COVERS 0
static inline NSURL *SGAlbumCoverStillURL(NSString *album) { return nil; }
static inline NSString *SGAlbumCoverStillToken(NSString *album) { return nil; }
static inline void SGAlbumCoverBindHost(UIImageView *host, NSString *track, NSString *album) {}
static inline NSArray<NSString *> *SGAlbumCoverMetadataKeys(NSDictionary *metadata) { return @[]; }
static inline NSString *SGAlbumCoverDigest(UIImage *image) { return nil; }
#endif
#import "Shared/Player/PlayerEvents.h"
#import "SGRBridges.h"
#import "SGRField.h"
#include <stdatomic.h>
#import "SGRedesign.h"
#import "SGRRestyle.h"
#if __has_include("SGRAnimatedCovers.h")
#import "SGRAnimatedCovers.h"
#define SGR_HAS_ANIMATED_COVERS 1
#else
#define SGR_HAS_ANIMATED_COVERS 0
#endif

#pragma mark - now playing artwork

NSNotificationName const SGRNowPlayingArtworkDidChangeNotification = @"spotifyglass.redesign.nowPlayingArtworkDidChange";

@interface SGRWantedArtwork : NSObject
@property(nonatomic, copy) NSString *track, *album, *source, *revision;
@property(nonatomic, copy) NSSet<NSString *> *metadataKeys;
@property(nonatomic) unsigned long generation;
@end
@implementation SGRWantedArtwork
@end

@interface SGRDisplayedArtwork : NSObject
@property(nonatomic, copy) NSString *track, *album, *source, *revision, *identity;
@property(nonatomic) SGRArtworkQuality quality;
@property(nonatomic, strong) UIImage *image;
@end
@implementation SGRDisplayedArtwork
@end

static SGRWantedArtwork *wanted;
static SGRDisplayedArtwork *displayed;
static __weak UIImageView *sg_barCover;
static NSURLSessionDataTask *sg_fetch;
static atomic_ulong sg_fetchGeneration;
static BOOL sg_resignedActive;

static BOOL artworkIsActive(void) {
    return !sg_resignedActive && SGRArtworkAppIsActive();
}

static void cancelFetch(void) {
    atomic_fetch_add(&sg_fetchGeneration, 1);
    [sg_fetch cancel];
    sg_fetch = nil;
}

static BOOL canPublishFetch(unsigned long generation) {
    return wanted && generation == wanted.generation && generation == atomic_load(&sg_fetchGeneration) && artworkIsActive();
}

// Retries of a fetch that failed, and how long before each.
static const NSTimeInterval kFetchRetry = 2;
static const NSUInteger kFetchAttempts = 2;

static void artworkLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void artworkLog(NSString *format, ...) {
    static NSUInteger logged;
    if (logged++ >= 40) return;
    va_list args;
    va_start(args, format);
    SGLog(@"redesign kit: artwork %@", [[NSString alloc] initWithFormat:format arguments:args]);
    va_end(args);
}

// The image id in a metadata value: spotify:image:<id>, or an https URL ending in it.
static NSString *imageIDIn(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length]) return nil;
    NSString *string = value;
    if ([string hasPrefix:@"spotify:image:"]) return [string substringFromIndex:@"spotify:image:".length];
    if ([string hasPrefix:@"https://"]) return string.lastPathComponent;
    return nil;
}

static NSString *choiceKey(NSString *album, NSString *token) {
    return token ? [NSString stringWithFormat:@"choice:%@:%@", album, token] : nil;
}

// The picture a track names, largest first, and where it can be fetched from. A local file's cover the
// user picked (Shared/LocalFiles) is a file of its own, named afresh for every new one, so its name is
// the picture.
static NSString *pictureOf(SPTPlayerTrack *track, NSURL **url) {
    NSString *album = SGTrackAlbumURI(track);
    NSURL *custom = SGAlbumCoverStillURL(album);
    if (custom) {
        if (url) *url = custom;
        return choiceKey(album, custom.lastPathComponent);
    }
    NSDictionary *metadata = [track respondsToSelector:@selector(metadata)] ? track.metadata : nil;
    if (![metadata isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *field in @[@"image_xlarge_url", @"image_large_url", @"image_url", @"image_small_url"]) {
        NSString *stored = SGLocalFileCoverInURL(metadata[field]);
        if (stored) {
            if (url) *url = [NSURL fileURLWithPath:stored];
            return [@"local:" stringByAppendingString:stored];
        }
        NSString *value = metadata[field], *identifier = imageIDIn(value);
        if (!identifier) continue;
        NSURL *remote = [value hasPrefix:@"https://"] ? [NSURL URLWithString:value]
            : [NSURL URLWithString:[@"https://i.scdn.co/image/" stringByAppendingString:identifier]];
        if (url) *url = remote;
        return remote.absoluteString;
    }
    return nil;
}

static void display(SGRDisplayedArtwork *next) {
    displayed = next;
    [NSNotificationCenter.defaultCenter postNotificationName:SGRNowPlayingArtworkDidChangeNotification object:nil];
}
static void publish(UIImage *image, NSString *key, SGRArtworkQuality quality) {
    if (![wanted.source isEqual:key]) return;
    if ([displayed.track isEqual:wanted.track] && [displayed.source isEqual:key] &&
        (quality < displayed.quality || (quality == displayed.quality && image == displayed.image))) return;
    SGRDisplayedArtwork *next = [SGRDisplayedArtwork new];
    next.track = wanted.track;
    next.album = wanted.album;
    next.source = key;
    next.revision = wanted.revision;
    next.image = image;
    next.quality = quality;
    next.identity = quality == SGRArtworkQualityExact ? [key stringByAppendingString:@"#exact"] : NSUUID.UUID.UUIDString;
    display(next);
}

static NSURLSession *artworkSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.defaultSessionConfiguration;
        // An image id is the picture's own digest, so a stored answer never goes stale.
        NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        configuration.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:24 * 1024 * 1024
                                                               directoryURL:[caches URLByAppendingPathComponent:@"spotifyglass-artwork"]];
        configuration.requestCachePolicy = NSURLRequestReturnCacheDataElseLoad;
        configuration.timeoutIntervalForRequest = 20;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

// A stored cover is read and decoded off the main thread; there is nothing to try again.
static void followPlayer(BOOL force);
static void finishPicture(unsigned long generation, NSString *key, UIImage *image) {
    if (!canPublishFetch(generation)) return;
    followPlayer(NO);
    if (canPublishFetch(generation)) publish(image, key, SGRArtworkQualityExact);
}
static void loadStoredPicture(NSString *key, NSURL *url) {
    unsigned long generation = atomic_load(&sg_fetchGeneration);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (generation != atomic_load(&sg_fetchGeneration)) return;
        UIImage *image = [UIImage imageWithContentsOfFile:url.path];
        if (generation != atomic_load(&sg_fetchGeneration)) return;
        image = image.imageByPreparingForDisplay ?: image;
        if (generation != atomic_load(&sg_fetchGeneration)) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!canPublishFetch(generation)) return;
            if (!image) artworkLog(@"%@ not read, the screens stand in", key);
            else finishPicture(generation, key, image);
        });
    });
}

static void fetchPicture(NSString *key, NSURL *url, NSUInteger attempt) {
    if (url.isFileURL) {
        loadStoredPicture(key, url);
        return;
    }
    unsigned long generation = atomic_load(&sg_fetchGeneration);
    CFTimeInterval started = CACurrentMediaTime();
    sg_fetch = [artworkSession() dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if (error.code == NSURLErrorCancelled || generation != atomic_load(&sg_fetchGeneration)) return;
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        UIImage *image = data.length && status == 200 ? [UIImage imageWithData:data] : nil;
        if (generation != atomic_load(&sg_fetchGeneration)) return;
        // Decoded here, off the main thread, rather than on the first frame that draws it.
        image = image.imageByPreparingForDisplay ?: image;
        if (generation != atomic_load(&sg_fetchGeneration)) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!canPublishFetch(generation)) return;
            sg_fetch = nil;
            if (!image) {
                artworkLog(@"%@ not fetched (%ld, %@), attempt %lu", key, (long)status, error.localizedDescription, (unsigned long)attempt + 1);
                if (attempt + 1 >= kFetchAttempts) return;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kFetchRetry * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (canPublishFetch(generation) && !([displayed.track isEqual:wanted.track] && [displayed.source isEqual:key] && displayed.quality == SGRArtworkQualityExact)) {
                        fetchPicture(key, url, attempt + 1);
                    }
                });
                return;
            }
            artworkLog(@"%@ fetched %.0fx%.0f in %.0f ms", key, image.size.width, image.size.height, (CACurrentMediaTime() - started) * 1000);
            finishPicture(generation, key, image);
        });
    }];
    [sg_fetch resume];
}

// A local file whose metadata names no picture: its own cover, found where Spotify shows it elsewhere
// (Shared/LocalFiles/LocalCover.m), as the picture the track names, so a screen's placeholder never
// replaces it. A cover picked in Edit info is named by the metadata and never gets here. NO when there
// is none to publish.
static BOOL publishLocalCover(void) {
    if (![wanted.source hasPrefix:@"track:"]) return NO;
    BOOL isMetadata = NO;
    UIImage *cover = SGLocalFileFallbackCover(SGPlayerState().track);
    (void)isMetadata;
    if (!cover) return NO;
    SGRArtworkQuality quality = isMetadata ? SGRArtworkQualityExact : SGRArtworkQualityLow;
    publish(cover, wanted.source, quality);
    return YES;
}

// Brings the playing track's picture up to date with the player's state, and fetches a picture newly
// wanted. Called on every state report and before any view read is believed, whichever comes first.
static void followPlayer(BOOL force) {
    SPTPlayerTrack *track = SGPlayerState().track;
    NSString *uri = SGURIString(track.URI);
    if (displayed.revision && ![displayed.revision isEqual:SGAlbumCoverStillToken(displayed.album)]) display(nil);
    if (!uri) {
#if SGR_HAS_ANIMATED_COVERS
        [SGRExtraCovers() barImage:nil track:nil album:nil keys:nil];
#endif
        if (wanted) cancelFetch();
        wanted = nil;
        SGAlbumCoverBindHost(sg_barCover, nil, nil);
        return;
    }
    NSString *album = SGTrackAlbumURI(track);
    SGAlbumCoverBindHost(sg_barCover, uri, album);
    NSURL *url = nil;
    NSString *key = pictureOf(track, &url) ?: [@"track:" stringByAppendingString:uri];
    NSSet *keys = [NSSet setWithArray:SGAlbumCoverMetadataKeys(track.metadata)];
#if SGR_HAS_ANIMATED_COVERS
    [SGRExtraCovers() barImage:sg_barCover track:uri album:album keys:keys];
#endif
    if (!force && [wanted.track isEqual:uri] && (wanted.album == album || [wanted.album isEqual:album]) &&
        [wanted.source isEqual:key] && [wanted.metadataKeys isEqual:keys]) {
        if (artworkIsActive()) publishLocalCover();
        return;
    }
    cancelFetch();
    wanted = [SGRWantedArtwork new];
    wanted.track = uri; wanted.album = album; wanted.source = key; wanted.metadataKeys = keys;
    wanted.revision = [key hasPrefix:@"choice:"] ? url.lastPathComponent : nil;
    wanted.generation = atomic_load(&sg_fetchGeneration);
    if (!artworkIsActive()) return;
    if ([key isEqual:displayed.source] && displayed.quality == SGRArtworkQualityExact) {
        publish(displayed.image, key, SGRArtworkQualityExact);
        return;
    }
    if (url) fetchPicture(key, url, 0);
    else publishLocalCover();
}

void SGRSetNowPlayingArtwork(UIImage *image, NSString *trackURI, SGRArtworkQuality quality) {
    if (!image || !artworkIsActive()) return;
    followPlayer(NO);
    if (!wanted || wanted.revision || (trackURI && ![trackURI isEqual:wanted.track])) return;
    NSString *digest = SGAlbumCoverDigest(image);
    if (!(digest && [wanted.metadataKeys containsObject:digest]) &&
        !(trackURI && [wanted.source hasPrefix:@"track:"])) return;
    publish(image, wanted.source, MIN(quality, SGRArtworkQualityHigh));
}

UIImage *SGRNowPlayingArtwork(NSString **trackURI, NSString **identity) {
    if (trackURI) *trackURI = displayed.track;
    if (identity) *identity = displayed.identity;
    return displayed.image;
}

// The player's reports, in the order they come.
@interface SGRArtworkFollower : NSObject <SGPlayerStateObserver>
@end

@implementation SGRArtworkFollower
- (void)playerStateDidReport:(SPTPlayerState *)state {
    followPlayer(NO);
}
- (void)playerStateDidChange:(SPTPlayerState *)state {
    followPlayer(NO);
}
@end

static SGRArtworkFollower *sg_follower;

static char kBarCardKey, kBarImageKey;
static __weak UIView *sg_barView;

static void publishBarArtwork(void) {
    if (!artworkIsActive()) return;
    UIView *card = SGRFindByIdentifier(sg_barView, @"SPTNowPlayingBar", &kBarCardKey);
    UIView *holder = SGRFindByIdentifier(card, @"Encore.ImageView", &kBarImageKey);
    UIImageView *cover = nil;
    for (UIView *sub in holder.subviews) {
        if ([sub isKindOfClass:UIImageView.class]) cover = (UIImageView *)sub;
    }
    if (sg_barCover != cover) {
        UIImageView *old = sg_barCover;
        sg_barCover = cover;
        SGAlbumCoverBindHost(old, nil, nil);
    }
    followPlayer(NO);
    SGRSetNowPlayingArtwork(cover.image, nil, SGRArtworkQualityLow);
}

%group SGRBarArtworkHooks
%hook UIImageView
- (void)setImage:(UIImage *)image {
    %orig;
#if SGR_HAS_ANIMATED_COVERS
    if (SGFlag(SGRKeyAnimatedCoversEverywhere, NO)) {
        if (NSThread.isMainThread) [SGRExtraCovers() imageChanged:self];
        else dispatch_async(dispatch_get_main_queue(), ^{ [SGRExtraCovers() imageChanged:self]; });
    }
#endif
    if (NSThread.isMainThread && self == sg_barCover) SGRSetNowPlayingArtwork(self.image, nil, SGRArtworkQualityLow);
}
%end
%hook _TtC18NowPlaying_BarImpl27NowPlayingBarViewController
- (void)viewDidLayoutSubviews {
    %orig;
    sg_barView = ((UIViewController *)self).viewIfLoaded;
    publishBarArtwork();
}
%end
%end

#pragma mark - the player's open and close

BOOL SGRPlayerIsTransitioning(void) {
    return SGPlayerTransitionEnds() > 0;
}

@interface SGRTransitionObservation : NSObject
@property (nonatomic, strong) NSArray *tokens;
@end

@implementation SGRTransitionObservation
- (void)dealloc {
    for (id token in self.tokens) [NSNotificationCenter.defaultCenter removeObserver:token];
}
@end

static char kTransitionKey;

void SGRObservePlayerTransition(id owner, void (^changed)(id owner)) {
    if (!owner || !changed) return;
    __weak id weakOwner = owner;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSMutableArray *tokens = [NSMutableArray array];
    for (NSNotificationName name in @[SGPlayerTransitionNotification, SGPlayerTransitionEndedNotification]) {
        [tokens addObject:[center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            id strongOwner = weakOwner;
            if (strongOwner) changed(strongOwner);
        }]];
    }
    SGRTransitionObservation *observation = [SGRTransitionObservation new];
    observation.tokens = tokens;
    NSMutableArray *kept = objc_getAssociatedObject(owner, &kTransitionKey);
    if (!kept) {
        kept = [NSMutableArray array];
        objc_setAssociatedObject(owner, &kTransitionKey, kept, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [kept addObject:observation];
}

%ctor {
    if (!SGRedesignedUI()) return;
    // Ahead of the watchers, so the picture a track wants is known before any screen is read for it.
    sg_follower = [SGRArtworkFollower new];
    SGAddPlayerStateObserver(sg_follower);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
#if SGR_HAS_ALBUM_COVERS
    [center addObserverForName:SGAlbumCoverChanged object:nil queue:nil usingBlock:^(NSNotification *note) {
        if ([note.userInfo[SGAlbumCoverChangeKindKey] isEqual:SGAlbumCoverChangeKeys]) return;
        if (NSThread.isMainThread) followPlayer(NO);
        else dispatch_async(dispatch_get_main_queue(), ^{ followPlayer(NO); });
    }];
#endif
    [center addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        sg_resignedActive = YES;
        cancelFetch();
    }];
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        sg_resignedActive = NO;
        followPlayer(YES);
        publishBarArtwork();
    }];
    // A cover picked or removed for the local file playing changes the picture with no new track, so the
    // track is looked at again. Posted on the main thread.
    [NSNotificationCenter.defaultCenter addObserverForName:SGLocalFileEditsDidChangeNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        if ([note.object isEqual:wanted.track]) followPlayer(YES);
    }];
    %init(SGRBarArtworkHooks);
    SGRequireClasses(@[@"_TtC18NowPlaying_BarImpl27NowPlayingBarViewController"]);
}
