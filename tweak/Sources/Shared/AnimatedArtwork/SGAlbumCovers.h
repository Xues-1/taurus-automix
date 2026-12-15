#import "AnimatedArtwork.h"

// Main-thread API. Capture the Spotify album URI when opening the menu, not when the
// picker or sheet returns. Never pass a page title in place of a missing identity.
#define SGAlbumCoverChanged @"app.retrine.albumCover.changed" // object: affected URI, nil for Remove All
#define SGAlbumCoverChangedURIsKey @"uris"
#define SGAlbumCoverChangeKindKey @"kind"
#define SGAlbumCoverChangeKeys @"keys"
#define SGAlbumCoverChangeStill @"still"
static inline BOOL SGAlbumCoverMotionChanged(NSNotification *note) {
    id kind = note.userInfo[SGAlbumCoverChangeKindKey];
    return ![kind isEqual:SGAlbumCoverChangeKeys] && ![kind isEqual:SGAlbumCoverChangeStill];
}
NSString *SGAlbumCoverStillToken(NSString *albumURI);
NSString *SGAlbumCoverUniqueAlbum(NSString *digest);
NSNumber *SGAlbumCoverGeneration(NSString *albumURI);
NSDictionary *SGAlbumCoverPeekRecord(NSString *albumURI);
NSURL *SGAlbumCoverPinImport(NSString *albumURI);
typedef NS_ENUM(NSUInteger, SGLocalCoverResult) {
    SGLocalCoverAutomatic, SGLocalCoverSelectedUnavailable, SGLocalCoverPlayable
};
SGMotionTicket *SGAlbumCoverPeek(NSString *albumURI, NSURL *resolvedTrackAddress, void (^done)(SGLocalCoverResult, NSURL *));
BOOL SGAlbumCoverHasStills(void);
NSURL *SGAlbumCoverStillURL(NSString *albumURI);
NSString *SGAlbumCoverDigest(UIImage *image);
@protocol SGAlbumCoverPresentation <NSObject>
@end
#define SGAlbumCoverPosterDidAppear @"app.retrine.albumCover.posterDidAppear"
BOOL SGAlbumCoverShowsSelection(UIImageView *host, NSString *owner, NSString *album);
void SGAlbumCoverMarkOwnedImageView(UIImageView *view);
// An explicit host never falls back to digest matching. A nil owner releases its presentation.
void SGAlbumCoverBindHost(UIImageView *view, NSString *owner, NSString *albumURI);
void SGAlbumCoverObserveOverlay(UIImageView *view, void (^changed)(UIImage *overlay));
void SGAlbumCoverObserveMetadata(NSString *albumURI, NSDictionary *metadata);
void SGAlbumCoverListRequested(void);
NSString *SGAlbumCoverImageKey(id url);
NSArray<NSString *> *SGAlbumCoverMetadataKeys(NSDictionary *metadata);
void SGListCoverPublish(NSDictionary<NSString *, NSURL *> *byKey);
#define SGAlbumCoverSource @"choice"
NSDictionary *SGAlbumCoverChoice(NSString *albumURI, NSError **error);
// nil ticket: Automatic (no callback). Otherwise done receives a leased playable URL
// or nil (selected but unavailable); retain that URL, not just its path, while reading.
SGMotionTicket *SGAlbumCoverResolve(NSString *albumURI, CGFloat pixels, void (^done)(NSURL *file));
// Rows: id, storefront, title; year, trackCount, artwork (URL template) when known.
// nil means query failed; an empty array means no matching animated releases.
void SGAlbumCoverEditions(NSString *artist, NSString *album, void (^done)(NSArray<NSDictionary *> *rows));

// Begin before requesting any asynchronous picker/edition work. One edit per URI;
// starting its replacement, removing, or clearing invalidates outstanding work.
// Use one terminal action per edit. Observe progress.fractionCompleted; cancel on
// dismissal. Completion runs on main, including cancellation, with nil on success.
// Cancellation: NSUserCancelledError. An unavailable edition: NSURLErrorResourceUnavailable.
// Provider, filesystem and AVFoundation errors preserve their domains for the sheet.
@interface SGAlbumCoverEdit : NSObject
+ (instancetype)beginForAlbum:(NSString *)albumURI;
@property (nonatomic, readonly) NSProgress *progress;
- (void)cancel;
- (void)importProvider:(NSItemProvider *)provider typeIdentifier:(NSString *)type done:(void (^)(NSError *))done;
- (void)selectEdition:(NSDictionary *)row done:(void (^)(NSError *))done;
@end
BOOL SGAlbumCoverRemove(NSString *albumURI, NSError **error);
BOOL SGAlbumCoverRemoveAll(NSError **error);
void SGAlbumCoverUsage(void (^done)(NSUInteger count, uint64_t bytes, NSError *error));

// A Photos crop shares the lifetime of its immutable master. nil for download-store files.
NSURL *SGAlbumCoverCropURL(NSURL *master, CGFloat ratio);
void SGAlbumCoverMakeCrop(NSURL *master, NSURL *crop, CGFloat ratio, void (^done)(NSURL *file));
