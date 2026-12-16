#import "SGLosslessStore.h"
#import "SGLosslessFileGeneration.h"
#import <AudioToolbox/AudioToolbox.h>
#import <errno.h>
#import <fcntl.h>
#import <stdatomic.h>
#import <unistd.h>

static NSString *const kIndex = @".index.plist";   // track URI -> file name

// Owned by the coordinator's serial store queue (sg_storeQueue).
static NSDictionary *sg_indexCache;
static NSArray<NSNumber *> *sg_indexGeneration;
static uint64_t sg_indexRevision;
static NSArray<NSString *> *sg_dirFiles;
static NSArray<NSNumber *> *sg_dirGeneration;
static uint64_t sg_dirRevision;

static void invalidateStoreCaches(void) {
    sg_indexCache = nil;
    sg_indexGeneration = nil;
    sg_dirFiles = nil;
    sg_dirGeneration = nil;
}

static NSArray<NSNumber *> *statGeneration(NSString *path, int *errOut) {
    struct stat info;
    if (stat(path.fileSystemRepresentation, &info) != 0) {
        if (errOut) *errOut = errno;
        return nil;
    }
    if (errOut) *errOut = 0;
    return @[@(info.st_dev), @(info.st_ino), @(info.st_size),
             @(info.st_mtimespec.tv_sec), @(info.st_mtimespec.tv_nsec),
             @(info.st_ctimespec.tv_sec), @(info.st_ctimespec.tv_nsec)];
}

static BOOL sg_created;
static NSString *directoryPath(void) {
    static NSString *directory;
    if (!directory) {
        NSString *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        directory = [documents stringByAppendingPathComponent:@"Lossless"];
    }
    return directory;
}

NSString *SGLosslessStoreDirectory(void) {
    NSString *path = directoryPath();
    if (!sg_created) sg_created = [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:NULL];
    return path;
}

static dispatch_source_t sg_watch;
static BOOL sg_parent;
static _Atomic uint64_t sg_revision;
uint64_t SGLosslessStoreRevision(void) { return atomic_load(&sg_revision); }

BOOL SGLosslessStoreObserve(dispatch_queue_t queue, dispatch_block_t changed) {
    NSString *path = SGLosslessStoreDirectory();
    BOOL parent = !sg_created;
    if (sg_watch && sg_parent == parent) return YES;
    if (sg_watch) { dispatch_source_cancel(sg_watch); sg_watch = nil; }
    NSString *watched = parent ? path.stringByDeletingLastPathComponent : path;
    int fd = open(watched.fileSystemRepresentation, O_EVTONLY | O_DIRECTORY);
    if (fd < 0 && !parent) {
        sg_created = NO;
        parent = YES;
        fd = open(path.stringByDeletingLastPathComponent.fileSystemRepresentation, O_EVTONLY | O_DIRECTORY);
    }
    if (fd < 0) return NO;
    sg_parent = parent;
    dispatch_source_t watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, fd,
        DISPATCH_VNODE_WRITE | DISPATCH_VNODE_RENAME | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_REVOKE, queue);
    sg_watch = watch;
    dispatch_source_set_cancel_handler(watch, ^{ close(fd); });
    dispatch_source_set_event_handler(watch, ^{
        if (sg_watch != watch) return;
        if (parent || dispatch_source_get_data(watch) & (DISPATCH_VNODE_RENAME | DISPATCH_VNODE_DELETE | DISPATCH_VNODE_REVOKE)) {
            dispatch_source_cancel(watch);
            sg_watch = nil;
            sg_created = NO;
            SGLosslessStoreObserve(queue, changed);
        }
        invalidateStoreCaches();
        atomic_fetch_add(&sg_revision, 1);
        dispatch_async(dispatch_get_main_queue(), changed);
    });
    dispatch_resume(watch);
    return YES;
}

static NSString *indexPath(void) {
    return [directoryPath() stringByAppendingPathComponent:kIndex];
}

static NSString *folded(NSString *text) {
    return [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
        stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSWidthInsensitiveSearch locale:nil];
}

// A file's title tag and length, read once per file and kept by name and modification date. Lossless.x
// looks things up on one serial queue, which is all that touches the cache.
static NSDictionary *tags(NSString *path) {
    static NSMutableDictionary<NSString *, NSDictionary *> *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    NSArray *generation = SGLosslessFileGeneration(path);
    if (!generation) { [cache removeObjectForKey:path]; return nil; }
    NSDictionary *entry = cache[path];
    if ([entry[@"generation"] isEqual:generation]) return entry[@"tags"];
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    AudioFileID file;
    if (AudioFileOpenURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], kAudioFileReadPermission, 0, &file) == noErr) {
        CFDictionaryRef info = NULL;
        UInt32 size = sizeof info;
        if (AudioFileGetProperty(file, kAudioFilePropertyInfoDictionary, &size, &info) == noErr && info) {
            NSDictionary *read = CFBridgingRelease(info);
            if (read[@kAFInfoDictionary_Title]) found[@"title"] = read[@kAFInfoDictionary_Title];
            if (read[@kAFInfoDictionary_ApproximateDurationInSeconds]) found[@"duration"] = @([read[@kAFInfoDictionary_ApproximateDurationInSeconds] doubleValue]);
        }
        AudioFileClose(file);
    }
    if (!entry && cache.count >= 256) [cache removeObjectForKey:cache.keyEnumerator.nextObject];
    cache[path] = @{@"generation":generation, @"tags":found};
    return found;
}

static NSDictionary *cachedIndex(void) {
    NSString *path = indexPath();
    int err = 0;
    NSArray<NSNumber *> *generation = statGeneration(path, &err);
    if (!generation) {
        sg_indexCache = nil;
        sg_indexGeneration = nil;
        return err == ENOENT ? nil : [NSDictionary dictionaryWithContentsOfFile:path];
    }
    uint64_t revision = atomic_load(&sg_revision);
    if (sg_indexCache && sg_indexRevision == revision && [sg_indexGeneration isEqual:generation]) {
        return sg_indexCache;
    }
    NSDictionary *loaded = [NSDictionary dictionaryWithContentsOfFile:path];
    NSArray<NSNumber *> *after = statGeneration(path, NULL);
    if (loaded && after && [after isEqual:generation] && atomic_load(&sg_revision) == revision) {
        sg_indexCache = loaded;
        sg_indexGeneration = after;
        sg_indexRevision = revision;
    } else {
        sg_indexCache = nil;
        sg_indexGeneration = nil;
    }
    return loaded;
}

static NSArray<NSString *> *audioFilesIn(NSString *directory) {
    NSArray<NSString *> *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:NULL];
    if (!names) return nil;
    NSMutableArray<NSString *> *audio = [NSMutableArray arrayWithCapacity:names.count];
    for (NSString *name in names) {
        NSString *extension = name.pathExtension.lowercaseString;
        if ([@[@"flac", @"m4a", @"caf"] containsObject:extension]) [audio addObject:name];
    }
    return audio;
}

static NSArray<NSString *> *cachedAudioFiles(NSString *directory) {
    int err = 0;
    NSArray<NSNumber *> *generation = statGeneration(directory, &err);
    if (!generation) {
        sg_dirFiles = nil;
        sg_dirGeneration = nil;
        return err == ENOENT ? nil : audioFilesIn(directory);
    }
    uint64_t revision = atomic_load(&sg_revision);
    if (sg_dirFiles && sg_dirRevision == revision && [sg_dirGeneration isEqual:generation]) {
        return sg_dirFiles;
    }
    NSArray<NSString *> *audio = audioFilesIn(directory);
    NSArray<NSNumber *> *after = statGeneration(directory, NULL);
    if (audio && after && [after isEqual:generation] && atomic_load(&sg_revision) == revision) {
        sg_dirFiles = audio;
        sg_dirGeneration = after;
        sg_dirRevision = revision;
    } else {
        sg_dirFiles = nil;
        sg_dirGeneration = nil;
    }
    return audio;
}

static NSString *find(NSString *uri, NSString *title, double duration) {
    NSString *directory = directoryPath();
    NSDictionary *index = cachedIndex();
    NSString *known = index[uri];
    if (known) {
        NSString *path = [directory stringByAppendingPathComponent:known];
        if ([NSFileManager.defaultManager fileExistsAtPath:path]) return path;
    }
    if (!title.length) return nil;
    NSString *wanted = folded(title);
    for (NSString *name in cachedAudioFiles(directory)) {
        NSString *path = [directory stringByAppendingPathComponent:name];
        NSDictionary *tag = tags(path);
        NSString *fileTitle = tag[@"title"];
        BOOL titled = fileTitle ? [folded(fileTitle) isEqualToString:wanted]
                                : [folded(name.stringByDeletingPathExtension) containsString:wanted];
        if (titled && (duration < 0 || fabs([tag[@"duration"] doubleValue] - duration) <= 2)) return path;
    }
    return nil;
}

NSString *SGLosslessStoreFile(NSString *uri, NSString *title, double duration) {
    return duration > 0 ? find(uri, title, duration) : find(uri, @"", 0);
}

BOOL SGLosslessStoreHas(NSString *uri, NSString *title) {
    return find(uri, title, -1) != nil;
}

BOOL SGLosslessStoreRemember(NSString *uri, NSString *path) {
    NSString *idxPath = indexPath();
    NSMutableDictionary *index = [NSMutableDictionary dictionaryWithContentsOfFile:idxPath] ?: [NSMutableDictionary dictionary];
    if ([index[uri] isEqualToString:path.lastPathComponent]) return YES;
    index[uri] = path.lastPathComponent;
    if (![index writeToFile:idxPath atomically:YES]) return NO;
    invalidateStoreCaches();
    return YES;
}

#pragma mark - what the Downloads page shows

static NSString *const kInfo = @".info.plist";   // file name -> {uri, title, artist, album, duration, cover}

static NSString *infoPath(void) {
    return [SGLosslessStoreDirectory() stringByAppendingPathComponent:kInfo];
}

NSString *SGLosslessCoversDirectory(void) {
    NSString *directory = [SGLosslessStoreDirectory() stringByAppendingPathComponent:@".covers"];
    [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    return directory;
}

NSDictionary *SGLosslessStoreInfo(NSString *fileName) {
    @synchronized (NSFileManager.defaultManager) {
        NSDictionary *all = [NSDictionary dictionaryWithContentsOfFile:infoPath()];
        NSDictionary *info = all[fileName];
        return [info isKindOfClass:NSDictionary.class] ? info : nil;
    }
}

void SGLosslessStoreSetInfo(NSString *fileName, NSDictionary *info) {
    if (!fileName.length || !info.count) return;
    @synchronized (NSFileManager.defaultManager) {
        NSMutableDictionary *all = [NSMutableDictionary dictionaryWithContentsOfFile:infoPath()] ?: [NSMutableDictionary dictionary];
        all[fileName] = info;
        [all writeToFile:infoPath() atomically:YES];
    }
}

void SGLosslessStoreForget(NSString *fileName) {
    if (!fileName.length) return;
    @synchronized (NSFileManager.defaultManager) {
        NSMutableDictionary *all = [NSMutableDictionary dictionaryWithContentsOfFile:infoPath()];
        NSString *cover = all[fileName][@"cover"];
        if (cover.length) [NSFileManager.defaultManager removeItemAtPath:[SGLosslessCoversDirectory() stringByAppendingPathComponent:cover.lastPathComponent] error:NULL];
        if (all[fileName]) {
            [all removeObjectForKey:fileName];
            [all writeToFile:infoPath() atomically:YES];
        }
        NSMutableDictionary *index = [NSMutableDictionary dictionaryWithContentsOfFile:indexPath()];
        BOOL changed = NO;
        for (NSString *uri in index.allKeys) {
            if ([index[uri] isEqualToString:fileName]) { [index removeObjectForKey:uri]; changed = YES; }
        }
        if (changed && [index writeToFile:indexPath() atomically:YES]) invalidateStoreCaches();
    }
}

#pragma mark - a FLAC's own tags and cover

static uint32_t be32(const uint8_t *b) { return ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | b[3]; }
static uint32_t le32(const uint8_t *b) { return ((uint32_t)b[3] << 24) | ((uint32_t)b[2] << 16) | ((uint32_t)b[1] << 8) | b[0]; }

NSDictionary<NSString *, NSString *> *SGLosslessReadTags(NSString *path, NSData **cover) {
    if (cover) *cover = nil;
    NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!file) return nil;
    NSMutableDictionary<NSString *, NSString *> *tags = [NSMutableDictionary dictionary];
    NSData *bestPicture = nil;
    uint32_t bestType = 99;
    BOOL isFlac = NO;
    @try {
        NSData *head = [file readDataOfLength:10];
        unsigned long long position = 0;
        if (head.length == 10 && memcmp(head.bytes, "ID3", 3) == 0) {
            const uint8_t *b = head.bytes;
            position = (((unsigned long long)(b[6] & 0x7F)) << 21 | ((b[7] & 0x7F) << 14) | ((b[8] & 0x7F) << 7) | (b[9] & 0x7F)) + 10;
        }
        [file seekToFileOffset:position];
        NSData *magic = [file readDataOfLength:4];
        if (magic.length == 4 && memcmp(magic.bytes, "fLaC", 4) == 0) {
            isFlac = YES;
            position += 4;
            for (int blocks = 0; blocks < 64; blocks++) {
                [file seekToFileOffset:position];
                NSData *header = [file readDataOfLength:4];
                if (header.length < 4) break;
                const uint8_t *b = header.bytes;
                BOOL last = (b[0] & 0x80) != 0;
                int type = b[0] & 0x7F;
                uint32_t length = ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | b[3];
                position += 4;
                if ((type == 4 && length < (1u << 20)) || (type == 6 && length < (24u << 20))) {
                    NSData *body = [file readDataOfLength:length];
                    if (body.length < length) break;
                    const uint8_t *p = body.bytes;
                    NSUInteger n = body.length, o = 0;
                    if (type == 4 && n >= 8) {                       // Vorbis comment: "KEY=value" lines
                        o = 4 + le32(p);
                        if (o + 4 <= n) {
                            uint32_t count = le32(p + o);
                            o += 4;
                            for (uint32_t i = 0; i < count && o + 4 <= n; i++) {
                                uint32_t l = le32(p + o);
                                o += 4;
                                if (l > n - o) break;
                                NSString *line = [[NSString alloc] initWithBytes:p + o length:l encoding:NSUTF8StringEncoding];
                                o += l;
                                NSRange equals = [line rangeOfString:@"="];
                                if (equals.location == NSNotFound) continue;
                                NSString *key = [line substringToIndex:equals.location].uppercaseString;
                                NSString *value = [line substringFromIndex:NSMaxRange(equals)];
                                NSString *name = [key isEqualToString:@"TITLE"] ? @"title" : [key isEqualToString:@"ARTIST"] ? @"artist"
                                               : [key isEqualToString:@"ALBUM"] ? @"album" : nil;
                                if (name && value.length && !tags[name]) tags[name] = value;
                            }
                        }
                    } else if (type == 6 && n >= 32) {               // picture: type, mime, description, size, data
                        uint32_t pictureType = be32(p);
                        o = 4;
                        uint32_t mime = be32(p + o); o += 4 + mime;
                        if (o + 4 <= n) { uint32_t description = be32(p + o); o += 4 + description; }
                        o += 16;                                    // width, height, depth, colours
                        if (o + 4 <= n) {
                            uint32_t size = be32(p + o);
                            o += 4;
                            if (size && size <= n - o && pictureType < bestType) {
                                bestType = pictureType;
                                bestPicture = [body subdataWithRange:NSMakeRange(o, size)];
                                if (pictureType == 3) bestType = 3;   // the front cover: best there is
                            }
                        }
                    }
                }
                position += length;
                if (last) break;
            }
        }
    } @catch (NSException *exception) {
    } @finally {
        [file closeFile];
    }
    if (!isFlac) return nil;
    if (cover) *cover = bestPicture;
    return tags;
}
