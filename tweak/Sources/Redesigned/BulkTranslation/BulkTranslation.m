#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "BulkTranslation.h"
#import "BulkTracks.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "Shared/SpotifyMetadata/SGSpotifyMetadata.h"

static void fetchContextTracks(SGRBulkTracks *collector, void (^done)(NSArray<SGRBulkTrack *> *tracks)) {
    NSURL *url = collector.nextURL;
    if (!url) { done(collector.tracks); return; }
    NSString *path = url.path;
    if (url.query.length) path = [path stringByAppendingFormat:@"?%@", url.query];
    SGSpotifyMetadataRequest(path, nil, ^(NSData *data, NSInteger status, NSError *error) {
        if (error || status < 200 || status >= 300 || !data.length) {
            done(collector.tracks);
            return;
        }
        id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![collector consume:json]) {
            done(collector.tracks);
            return;
        }
        if (collector.nextURL) fetchContextTracks(collector, done);
        else done(collector.tracks);
    });
}

static void translateNextTrack(NSArray<SGRBulkTrack *> *tracks, NSUInteger index, NSString *language,
                               NSUInteger translatedCount, UIAlertController *progress, BOOL *cancelled) {
    if (*cancelled || index >= tracks.count) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [progress dismissViewControllerAnimated:YES completion:^{
                UIAlertController *done = [UIAlertController alertControllerWithTitle:@"Bulk Translation Complete"
                    message:[NSString stringWithFormat:@"Translated %lu of %lu tracks.", (unsigned long)translatedCount, (unsigned long)tracks.count]
                    preferredStyle:UIAlertControllerStyleAlert];
                [done addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
                [SGTopController() presentViewController:done animated:YES completion:nil];
            }];
        });
        return;
    }
    SGRBulkTrack *track = tracks[index];
    dispatch_async(dispatch_get_main_queue(), ^{
        progress.message = [NSString stringWithFormat:@"%lu / %lu: %@", (unsigned long)(index + 1), (unsigned long)tracks.count, track.title ?: track.trackID];
    });
    SGLyricsFetch(track.trackID, ^(SGLyricsResult *result) {
        NSArray<SGKaraokeLine *> *lines = result.karaokeLines;
        if (!lines.count) {
            translateNextTrack(tracks, index + 1, language, translatedCount, progress, cancelled);
            return;
        }
        NSMutableArray<NSString *> *texts = [NSMutableArray arrayWithCapacity:lines.count];
        for (SGKaraokeLine *l in lines) [texts addObject:SGKaraokeLineText(l) ?: @""];
        if (SGGeminiKeySet()) {
            SGLyricsTranslateWithGemini(track.trackID, lines, language, ^(NSArray<NSString *> *out, NSString *err) {
                if (out.count == lines.count) {
                    for (NSUInteger i = 0; i < lines.count; i++) {
                        lines[i].translation = out[i];
                        lines[i].translationMade = YES;
                    }
                    SGLyricsSaveTranslation(track.trackID, language, lines);
                }
                translateNextTrack(tracks, index + 1, language, translatedCount + (out.count == lines.count ? 1 : 0), progress, cancelled);
            });
        } else if (SGOnDeviceTranslation.translationAvailable) {
            [SGOnDeviceTranslation translate:texts to:language done:^(NSArray<NSString *> *out, NSString *err) {
                if (out.count == lines.count) {
                    for (NSUInteger i = 0; i < lines.count; i++) {
                        lines[i].translation = out[i];
                        lines[i].translationMade = YES;
                    }
                    SGLyricsSaveTranslation(track.trackID, language, lines);
                }
                translateNextTrack(tracks, index + 1, language, translatedCount + (out.count == lines.count ? 1 : 0), progress, cancelled);
            }];
        } else {
            translateNextTrack(tracks, index + 1, language, translatedCount, progress, cancelled);
        }
    });
}

void SGRBulkTranslationPresent(NSString *contextURI, NSString *title) {
    SGRBulkTracks *collector = [[SGRBulkTracks alloc] initWithURI:contextURI];
    if (!collector) return;
    UIViewController *top = SGTopController();
    if (!top) return;
    __block BOOL cancelled = NO;
    UIAlertController *progress = [UIAlertController alertControllerWithTitle:title ?: @"Translating Lyrics"
                                                                    message:@"Loading track list…"
                                                             preferredStyle:UIAlertControllerStyleAlert];
    [progress addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) {
        cancelled = YES;
    }]];
    [top presentViewController:progress animated:YES completion:nil];
    fetchContextTracks(collector, ^(NSArray<SGRBulkTrack *> *tracks) {
        if (cancelled || !tracks.count) {
            [progress dismissViewControllerAnimated:YES completion:nil];
            return;
        }
        translateNextTrack(tracks, 0, SGLyricsGeminiLanguage(), 0, progress, &cancelled);
    });
}

void SGRPresentBulkTranslation(UIViewController *presenter, NSString *contextURI) {
    (void)presenter;
    SGRBulkTranslationPresent(contextURI, nil);
}
