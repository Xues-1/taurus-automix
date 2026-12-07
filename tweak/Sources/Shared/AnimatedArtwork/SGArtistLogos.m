#import "SGArtistLogos.h"
#import "SGArtistLogoMedia.h"
#import "Core/SGDataRoot.h"
#import "Shared/SpotifyMetadata/SGSpotifyAlbumIdentity.h"
#import <CommonCrypto/CommonDigest.h>
#import <sys/stat.h>
#import <dirent.h>
#import <fcntl.h>
#import <unistd.h>
#import <os/lock.h>

NSNotificationName const SGArtistLogosDidChangeNotification = @"app.retrine.artistLogos.changed";
static NSURL *root;
static int rootFD = -1;
static struct stat directoryID, manifestID;
static NSData *manifestDigest;
static NSString *const manifest = @"choices.plist";
static NSError *unavailable;
static NSString *activeCandidate;
static NSDictionary *records;
static NSMutableDictionary *artistRevisions;
static os_unfair_lock stampLock = OS_UNFAIR_LOCK_INIT;
static uint64_t bulkEpoch, choiceGeneration;
static const SGArtistLogoAdjustments defaults = {NO, 1, 0, SGArtistLogoTintOriginal};

static dispatch_queue_t store(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("app.retrine.artistLogos.store", DISPATCH_QUEUE_SERIAL); });
    return queue;
}
static NSError *problem(NSInteger code) { return [NSError errorWithDomain:NSCocoaErrorDomain code:code userInfo:nil]; }
static NSError *systemError(void) { return [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil]; }
static BOOL fail(NSError **error, NSError *reason) { if (error) *error = reason; return NO; }
static BOOL artist(id uri) {
    return SGSpotifyValidURI(uri, @"artist") && [uri canBeConvertedToEncoding:NSASCIIStringEncoding];
}
static BOOL uuid(id text) {
    return [text isKindOfClass:NSString.class] && [[[[NSUUID alloc] initWithUUIDString:text] UUIDString] isEqual:text];
}
static BOOL masterName(NSString *name) {
    return [name.pathExtension isEqual:@"png"] && uuid(name.stringByDeletingPathExtension);
}
static NSString *master(NSString *revision) {
    return [revision stringByAppendingPathExtension:@"png"];
}
static BOOL pendingName(NSString *name) {
    NSArray *parts = [name componentsSeparatedByString:@"."];
    return parts.count == 3 && [parts[0] isEqual:@"choices"] && uuid(parts[1]) && [parts[2] isEqual:@"pending"];
}
static BOOL openRegular(NSString *name, int flags, BOOL allowAbsent, int *fd, struct stat *identity, NSError **error) {
    *fd = openat(rootFD, name.fileSystemRepresentation, flags | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0600);
    if (*fd < 0) {
        if (allowAbsent && errno == ENOENT) { *identity = (struct stat){0}; return YES; }
        return fail(error, systemError());
    }
    NSError *reason = fstat(*fd, identity) ? systemError() :
        !S_ISREG(identity->st_mode) ? problem(NSFileReadInvalidFileNameError) : nil;
    if (!reason) return YES;
    close(*fd); *fd = -1; return fail(error, reason);
}
static BOOL writeAndClose(int fd, NSData *data, struct stat *identity, NSError **error) {
    NSError *reason = nil;
    size_t pos = 0;
    while (pos < data.length) {
        ssize_t n = write(fd, (const uint8_t *)data.bytes + pos, data.length - pos);
        if (n <= 0) { reason = n ? systemError() : problem(NSFileWriteUnknownError); break; }
        pos += n;
    }
    if (!reason && (fsync(fd) || fstat(fd, identity))) reason = systemError();
    if (!reason && identity->st_size != (off_t)data.length) reason = problem(NSFileWriteUnknownError);
    if (close(fd) && !reason) reason = systemError();
    return !reason || fail(error, reason);
}
static BOOL anchored(NSError **error) {
    struct stat path;
    if (lstat(root.fileSystemRepresentation, &path)) return fail(error, systemError());
    return (S_ISDIR(path.st_mode) && path.st_dev == directoryID.st_dev && path.st_ino == directoryID.st_ino) ||
        fail(error, problem(NSFileReadInvalidFileNameError));
}
static BOOL openRoot(NSError **error) {
    if (rootFD >= 0) return YES;
    NSURL *support = SGDataRoot(NSApplicationSupportDirectory);
    if (!support) return fail(error, problem(NSFileReadUnknownError));
    root = [support URLByAppendingPathComponent:@"ArtistLogos" isDirectory:NO];
    if (![NSFileManager.defaultManager createDirectoryAtURL:support withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    if (mkdir(root.fileSystemRepresentation, 0700) && errno != EEXIST) return fail(error, systemError());
    int fd = open(root.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return fail(error, systemError());
    if (fstat(fd, &directoryID)) { NSError *reason = systemError(); close(fd); return fail(error, reason); }
    if ((directoryID.st_mode & ALLPERMS) != 0700 && fchmod(fd, 0700)) {
        NSError *reason = systemError(); close(fd); return fail(error, reason);
    }
    if (!anchored(error) || ![root setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:error] || !anchored(error)) {
        close(fd); return NO;
    }
    rootFD = fd;
    return YES;
}
static BOOL sameObject(struct stat a, struct stat b) {
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino &&
        a.st_birthtimespec.tv_sec == b.st_birthtimespec.tv_sec && a.st_birthtimespec.tv_nsec == b.st_birthtimespec.tv_nsec;
}
static BOOL sameFile(struct stat a, struct stat b) {
    return a.st_mode == b.st_mode && sameObject(a,b) && a.st_size == b.st_size &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec;
}
static BOOL unchanged(NSString *name, struct stat verified, NSError **error) {
    struct stat now;
    if (fstatat(rootFD, name.fileSystemRepresentation, &now, AT_SYMLINK_NOFOLLOW)) return fail(error, systemError());
    return (sameFile(now, verified) && now.st_ctimespec.tv_sec == verified.st_ctimespec.tv_sec &&
        now.st_ctimespec.tv_nsec == verified.st_ctimespec.tv_nsec) || fail(error, problem(NSFileReadCorruptFileError));
}
static NSData *readManifest(int fd, NSError **error) {
    NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    return [file readDataToEndOfFileAndReturnError:error];
}
static NSData *sha256(NSData *data) {
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    for (NSUInteger offset = 0; offset < data.length;) {
        CC_LONG count = (CC_LONG)MIN(data.length - offset, UINT32_MAX);
        CC_SHA256_Update(&ctx, (const uint8_t *)data.bytes + offset, count);
        offset += count;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &ctx);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}
static NSArray *fileNames(NSError **error);
static BOOL authority(NSError **error) {
    if (unavailable) return fail(error, unavailable);
    struct stat current;
    int fd;
    NSError *reason = nil;
    if (anchored(&reason) && openRegular(manifest, O_RDONLY, YES, &fd, &current, &reason)) {
        if (!sameFile(current, manifestID)) {
            if (fd >= 0) close(fd);
            reason = problem(NSFileReadCorruptFileError);
        } else if (fd >= 0) {
            NSData *data = readManifest(fd, &reason);
            if (!reason && (!data || ![manifestDigest isEqualToData:sha256(data)])) reason = problem(NSFileReadCorruptFileError);
        } else {
            for (NSString *name in fileNames(&reason)) {
                if (!masterName(name)) continue;
                struct stat st;
                if (fstatat(rootFD, name.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW)) {
                    if (errno == ENOENT) continue;
                    reason = systemError(); break;
                }
                if (S_ISREG(st.st_mode)) { reason = problem(NSFileReadCorruptFileError); break; }
            }
        }
        if (!reason) return YES;
    }
    unavailable = reason;
    return fail(error, reason);
}
static BOOL discard(NSString *name, const struct stat *owner, NSError **error) {
    if (!authority(error)) return NO;
    const char *path = name.fileSystemRepresentation;
    struct stat now;
    if (!fstatat(rootFD, path, &now, AT_SYMLINK_NOFOLLOW)) {
        if (!S_ISREG(now.st_mode) || (owner && !sameObject(now, *owner))) return YES;
        if (!unlinkat(rootFD, path, 0)) return YES;
    }
    return errno == ENOENT || fail(error, systemError());
}
static NSArray *fileNames(NSError **error) {
    int fd = openat(rootFD, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    struct stat st;
    DIR *dir = fd >= 0 && !fstat(fd, &st) && sameObject(directoryID, st) && S_ISDIR(st.st_mode) ? fdopendir(fd) : NULL;
    if (!dir) {
        NSError *reason = systemError(); if (fd >= 0) close(fd);
        fail(error, reason); return nil;
    }
    NSMutableArray *names = [NSMutableArray array];
    struct dirent *item;
    for (;;) {
        errno = 0; item = readdir(dir);
        if (!item) break;
        NSString *name = [[NSString alloc] initWithBytes:item->d_name length:item->d_namlen encoding:NSUTF8StringEncoding];
        if (masterName(name) || pendingName(name)) [names addObject:name];
    }
    NSError *reason = errno ? systemError() : nil;
    closedir(dir);
    if (reason) { fail(error, reason); return nil; }
    return names;
}
static BOOL number(id n) {
    return [n isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)n) == CFNumberGetTypeID();
}
static BOOL integer(id n) {
    return number(n) && !CFNumberIsFloatType((__bridge CFNumberRef)n);
}
static BOOL inRange(CGFloat value, CGFloat low, CGFloat high) {
    return isfinite(value) && value >= low && value <= high;
}
static BOOL validAdjustments(SGArtistLogoAdjustments a) {
    return inRange(a.scale, 0.5, 2) && inRange(a.offsetY, -32, 32) &&
        a.tint >= SGArtistLogoTintOriginal && a.tint <= SGArtistLogoTintAccent;
}
static SGArtistLogoAdjustments adjustments(NSDictionary *row) {
    return (SGArtistLogoAdjustments){[row[@"trim"] boolValue], [row[@"scale"] doubleValue],
        [row[@"offsetY"] doubleValue], [row[@"tint"] integerValue], [row[@"removeBackground"] boolValue]};
}
static CGRect rectangle(NSArray *r) {
    return CGRectMake([r[0] doubleValue], [r[1] doubleValue], [r[2] doubleValue], [r[3] doubleValue]);
}
static BOOL validRow(id row) {
    if (![row isKindOfClass:NSDictionary.class] || !uuid(row[@"revision"])) return NO;
    id remove = row[@"removeBackground"];
    if ([row count] != (remove ? 7 : 6) || (remove && CFGetTypeID((__bridge CFTypeRef)remove) != CFBooleanGetTypeID())) return NO;
    NSArray *r = row[@"rect"];
    if (![r isKindOfClass:NSArray.class] || r.count != 4) return NO;
    for (id n in r) if (!number(n) || !inRange([n doubleValue], 0, 1)) return NO;
    CGRect rect = rectangle(r);
    id trim = row[@"trim"];
    return rect.origin.x < 1 && rect.origin.y < 1 && rect.size.width > 0 && rect.size.height > 0 &&
        CGRectGetMaxX(rect) > rect.origin.x && CGRectGetMaxY(rect) > rect.origin.y &&
        CGRectGetMaxX(rect) <= 1 && CGRectGetMaxY(rect) <= 1 &&
        trim && CFGetTypeID((__bridge CFTypeRef)trim) == CFBooleanGetTypeID() && integer(row[@"tint"]) &&
        number(row[@"scale"]) && number(row[@"offsetY"]) && validAdjustments(adjustments(row));
}
static NSDictionary *adjusted(NSDictionary *row, SGArtistLogoAdjustments a) {
    NSMutableDictionary *result = [@{@"revision":row[@"revision"], @"rect":row[@"rect"], @"trim":@(a.trim),
        @"scale":@(a.scale), @"offsetY":@(a.offsetY), @"tint":@(a.tint)} mutableCopy];
    if (a.removeBackground) result[@"removeBackground"] = @YES;
    return result;
}
static uint64_t bigEndian(const uint8_t *p, size_t width) {
    uint64_t value = 0;
    for (size_t i = 0; i < width; i++) value = (value << 8) | p[i];
    return value;
}
// Foundation narrows wide binary integer objects to NSNumber before schema validation.
static BOOL representableBinaryIntegers(NSData *data) {
    const size_t headerSize = 8, trailerSize = 32;
    const uint8_t *bytes = data.bytes;
    if (data.length < headerSize + trailerSize || memcmp(bytes, "bplist00", headerSize)) return NO;
    size_t end = data.length - trailerSize;
    const uint8_t *trailer = bytes + end;
    size_t width = trailer[6];
    uint64_t count = bigEndian(trailer + 8, 8), table = bigEndian(trailer + 24, 8);
    if (!width || width > 8 || table < headerSize || table > end || count > (end - table) / width) return NO;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t offset = bigEndian(bytes + table + i * width, width);
        if (offset < headerSize || offset >= table) return NO;
        uint8_t marker = bytes[offset];
        if ((marker >> 4) != 1 || marker < 0x14) continue;
        if (marker != 0x14 || table - offset < 17 || bigEndian(bytes + offset + 1, 8) != 0) return NO;
    }
    return YES;
}
static BOOL load(NSError **error) {
    if (records) return authority(error);
    if (!openRoot(error) || !anchored(error)) return NO;
    struct stat identity;
    int fd;
    if (!openRegular(manifest, O_RDONLY, YES, &fd, &identity, error)) return NO;
    NSDictionary *rows = @{};
    NSNumber *generation = @0;
    if (fd >= 0) {
        NSData *data = readManifest(fd, error);
        NSPropertyListFormat format;
        NSDictionary *snapshot = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:&format error:error] : nil;
        if (!snapshot) return NO;
        if (format == NSPropertyListBinaryFormat_v1_0 && !representableBinaryIntegers(data))
            return fail(error, problem(NSFileReadCorruptFileError));
        if (![snapshot isKindOfClass:NSDictionary.class]) return fail(error, problem(NSFileReadCorruptFileError));
        rows = snapshot[@"artists"]; generation = snapshot[@"generation"];
        if (snapshot.count != 2 || ![rows isKindOfClass:NSDictionary.class] || !integer(generation) ||
            [generation compare:@0] == NSOrderedAscending || ![generation isEqualToNumber:@(generation.unsignedLongLongValue)])
            return fail(error, problem(NSFileReadCorruptFileError));
        manifestDigest = sha256(data);
    }
    NSMutableSet *live = [NSMutableSet set];
    for (id uri in rows) {
        id row = rows[uri];
        if (!artist(uri) || !validRow(row) || [live containsObject:row[@"revision"]])
            return fail(error, problem(NSFileReadCorruptFileError));
        [live addObject:row[@"revision"]];
    }
    manifestID = identity;
    if (!authority(error)) return NO;
    records = rows; choiceGeneration = generation.unsignedLongLongValue;
    os_unfair_lock_lock(&stampLock);
    artistRevisions = [NSMutableDictionary dictionary];
    os_unfair_lock_unlock(&stampLock);
    return YES;
}
typedef BOOL (^Check)(NSError **);
static BOOL publish(NSDictionary *next, uint64_t generation, Check ready, NSError **error) {
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{@"artists":next, @"generation":@(generation)}
        format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    NSString *pending = [NSString stringWithFormat:@"choices.%@.pending", NSUUID.UUID.UUIDString];
    struct stat nextID;
    int fd;
    if (!data || !openRegular(pending, O_WRONLY | O_CREAT | O_EXCL, NO, &fd, &nextID, error)) return NO;
    BOOL ok = writeAndClose(fd, data, &nextID, error) && authority(error) && unchanged(pending, nextID, error) &&
        (!ready || ready(error));
    if (ok && renameat(rootFD, pending.fileSystemRepresentation, rootFD, manifest.fileSystemRepresentation))
        ok = fail(error, systemError());
    if (!ok) { discard(pending, &nextID, NULL); return NO; }
    struct stat installed;
    if (fstatat(rootFD, manifest.fileSystemRepresentation, &installed, AT_SYMLINK_NOFOLLOW)) unavailable = systemError();
    else if (!sameFile(nextID, installed)) unavailable = problem(NSFileReadCorruptFileError);
    manifestDigest = sha256(data); manifestID = nextID; records = next; choiceGeneration = generation;
    return YES;
}
static BOOL commit(NSString *uri, NSDictionary *row, Check ready, NSError **error) {
    if (choiceGeneration == UINT64_MAX) return fail(error, problem(NSFileWriteOutOfSpaceError));
    NSString *old = uri ? records[uri][@"revision"] : nil;
    NSString *previous = old && ![old isEqual:row[@"revision"]] ? master(old) : nil;
    struct stat prior = {};
    if (previous && fstatat(rootFD, previous.fileSystemRepresentation, &prior, AT_SYMLINK_NOFOLLOW) && errno != ENOENT)
        return fail(error, systemError());
    NSMutableDictionary *next = uri ? records.mutableCopy : [NSMutableDictionary dictionary];
    if (uri) next[uri] = row;
    if (!publish(next, choiceGeneration + 1, ready, error)) return NO;
    // Release the old table outside the freshness lock, including on a large bulk clear.
    __attribute__((objc_precise_lifetime)) NSMutableDictionary *retired = nil;
    os_unfair_lock_lock(&stampLock);
    if (!uri) {
        bulkEpoch++;
        retired = artistRevisions;
        artistRevisions = [NSMutableDictionary dictionary];
    } else {
        artistRevisions[uri] = @(choiceGeneration);
    }
    os_unfair_lock_unlock(&stampLock);
    (void)retired;
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:SGArtistLogosDidChangeNotification object:uri];
    });
    if (S_ISREG(prior.st_mode)) discard(previous, &prior, NULL);
    return YES;
}
static BOOL transaction(NSError **error, BOOL (^action)(NSError **)) {
    __block NSError *reason = nil;
    __block BOOL ok;
    dispatch_sync(store(), ^{ ok = load(&reason) && action(&reason); });
    if (error) *error = reason;
    return ok;
}
@interface SGArtistLogoEdit ()
@property (nonatomic, readonly) CGRect originalInk;
@property (nonatomic, readwrite) CGRect trimRect;
- (BOOL)current:(NSError **)error;
@end
@implementation SGArtistLogoEdit {
    uint64_t _epoch, _artistRevision;
}
- (instancetype)initWithArtist:(NSString *)uri {
    if ((self = [super init])) {
        _artistURI = [uri copy];
        os_unfair_lock_lock(&stampLock);
        _epoch = bulkEpoch; _artistRevision = [artistRevisions[uri] unsignedLongLongValue];
        os_unfair_lock_unlock(&stampLock);
        NSDictionary *row = records[uri];
        _revisionID = row[@"revision"];
        _adjustments = row ? adjustments(row) : defaults;
        if (row) _originalInk = _trimRect = rectangle(row[@"rect"]);
    }
    return self;
}
+ (instancetype)beginForArtist:(NSString *)uri error:(NSError **)error {
    if (!artist(uri)) { fail(error, problem(NSFileReadInvalidFileNameError)); return nil; }
    __block SGArtistLogoEdit *edit;
    transaction(error, ^BOOL(NSError **reason) { edit = [[self alloc] initWithArtist:uri]; return YES; });
    return edit;
}
- (BOOL)isSuperseded {
    os_unfair_lock_lock(&stampLock);
    BOOL superseded = _epoch != bulkEpoch || _artistRevision != [artistRevisions[_artistURI] unsignedLongLongValue];
    os_unfair_lock_unlock(&stampLock);
    return superseded;
}
- (BOOL)current:(NSError **)error {
    return !self.superseded || fail(error, problem(NSUserCancelledError));
}
- (void)importFile:(NSURL *)file progress:(NSProgress *)progress done:(void (^)(NSError *))done {
    [self importFile:file adjustments:defaults progress:progress done:done];
}
- (void)importFile:(NSURL *)file adjustments:(SGArtistLogoAdjustments)a progress:(NSProgress *)progress done:(void (^)(NSError *))done {
    if (!validAdjustments(a)) {
        dispatch_async(dispatch_get_main_queue(), ^{ done([NSError errorWithDomain:NSPOSIXErrorDomain code:EINVAL userInfo:nil]); });
        return;
    }
    SGArtistLogoNormalize(file, progress, ^(NSData *png, CGRect rect, NSError *decodeError) {
        NSError *error = decodeError;
        NSString *revision = NSUUID.UUID.UUIDString, *name = master(revision);
        Check current = ^BOOL(NSError **why) {
            return [self current:why] && (!progress.cancelled || fail(why, problem(NSUserCancelledError)));
        };
        __block struct stat candidate, verified;
        __block int fd;
        BOOL staged = png && transaction(&error, ^BOOL(NSError **why) {
            if (!current(why) || (!manifestID.st_mode && !publish(records, choiceGeneration, current, why))) return NO;
            if (unavailable) return fail(why, unavailable);
            if (!openRegular(name, O_WRONLY | O_CREAT | O_EXCL, NO, &fd, &candidate, why)) return NO;
            activeCandidate = name;
            return YES;
        });
        if (staged) {
            BOOL installed = writeAndClose(fd, png, &candidate, &error) && transaction(&error, ^BOOL(NSError **why) {
                if (!current(why) || !openRegular(name, O_RDONLY, NO, &fd, &verified, why)) return NO;
                if (sameObject(verified, candidate) && verified.st_size == (off_t)png.length) return YES;
                close(fd); return fail(why, problem(NSFileReadCorruptFileError));
            });
            BOOL decoded = installed && SGArtistLogoReadMaster(fd, png, &error) != nil;
            Check ready = ^BOOL(NSError **why) { return current(why) && unchanged(name, verified, why); };
            BOOL committed = decoded && transaction(&error, ^BOOL(NSError **why) {
                if (!ready(why)) return NO;
                NSDictionary *row = adjusted(@{@"revision":revision, @"rect":@[@(rect.origin.x), @(rect.origin.y),
                    @(rect.size.width), @(rect.size.height)]}, a);
                BOOL ok = commit(self.artistURI, row, ready, why);
                if (ok) activeCandidate = nil;
                return ok;
            });
            if (!committed) dispatch_sync(store(), ^{
                discard(name, &candidate, NULL);
                activeCandidate = nil;
            });
        }
        dispatch_async(dispatch_get_main_queue(), ^{ done(error); });
    });
}
- (BOOL)saveAdjustments:(SGArtistLogoAdjustments)a error:(NSError **)error {
    return transaction(error, ^BOOL(NSError **reason) {
        if (![self current:reason]) return NO;
        NSDictionary *row = records[self.artistURI];
        if (!row) return fail(reason, problem(NSFileNoSuchFileError));
        if (!validAdjustments(a)) return fail(reason, [NSError errorWithDomain:NSPOSIXErrorDomain code:EINVAL userInfo:nil]);
        return commit(self.artistURI, adjusted(row, a), nil, reason);
    });
}
- (BOOL)remove:(NSError **)error {
    return transaction(error, ^BOOL(NSError **reason) { return [self current:reason] && commit(self.artistURI, nil, nil, reason); });
}
@end

static void readLogo(SGArtistLogoEdit *edit, BOOL foreground, void (^done)(UIImage *, CGRect, NSError *)) {
    SGArtistLogoPerformMedia(^{
        NSError *error = nil;
        __block int fd = -1;
        BOOL admitted = transaction(&error, ^BOOL(NSError **why) {
            if (!edit) return fail(why, problem(NSFileReadInvalidFileNameError));
            struct stat st;
            return [edit current:why] && (!edit.revisionID || openRegular(master(edit.revisionID), O_RDONLY, NO, &fd, &st, why));
        });
        UIImage *image = admitted && fd >= 0 ? SGArtistLogoReadMaster(fd, nil, &error) : nil;
        CGRect ink = edit.originalInk;
        if (foreground && image && !edit.superseded) image = SGArtistLogoForeground(image, &ink);
        dispatch_async(dispatch_get_main_queue(), ^{
            if ((foreground || !admitted) && edit.superseded) done(nil, CGRectZero, problem(NSUserCancelledError));
            else done(image, ink, error);
        });
    });
}
void SGArtistLogoReadOriginal(SGArtistLogoEdit *edit, void (^done)(UIImage *, CGRect, NSError *)) {
    readLogo(edit, NO, done);
}
void SGArtistLogoRead(SGArtistLogoEdit *edit, void (^done)(UIImage *, NSError *)) {
    readLogo(edit, edit.adjustments.removeBackground, ^(UIImage *image, CGRect ink, NSError *error) {
        if (image && edit.adjustments.removeBackground) edit.trimRect = ink;
        done(image, error);
    });
}
uint64_t SGArtistLogoChoiceGeneration(NSError **error) {
    __block uint64_t value = 0;
    transaction(error, ^BOOL(NSError **reason) { value = choiceGeneration; return YES; });
    return value;
}
SGArtistLogoClearResult SGArtistLogosRemoveAll(NSError **error) {
    __block SGArtistLogoClearResult result = SGArtistLogoClearNotCommitted;
    transaction(error, ^BOOL(NSError **reason) {
        if (!commit(nil, nil, nil, reason)) return NO;
        result = SGArtistLogoClearCleanupIncomplete;
        NSArray *files = fileNames(reason);
        if (!files) return NO;
        BOOL ok = YES;
        for (NSString *name in files) if (![name isEqual:activeCandidate] && !discard(name, NULL, reason)) ok = NO;
        if (ok) result = SGArtistLogoClearComplete;
        return ok;
    });
    return result;
}
BOOL SGArtistLogosUsage(NSUInteger *count, uint64_t *bytes, NSError **error) {
    return transaction(error, ^BOOL(NSError **reason) {
        uint64_t total = 0;
        NSArray *files = fileNames(reason);
        if (!files) return NO;
        for (NSString *name in files) {
            if (!masterName(name)) continue;
            struct stat st;
            if (fstatat(rootFD, name.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW)) {
                if (errno == ENOENT) continue;
                return fail(reason, systemError());
            }
            if (S_ISREG(st.st_mode)) total += st.st_size;
        }
        if (count) *count = records.count;
        if (bytes) *bytes = total;
        return YES;
    });
}
