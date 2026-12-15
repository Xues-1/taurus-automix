#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "ArtistHiddenReleases.h"

NSNotificationName const SGRArtistHiddenReleasesDidChange = @"SGRArtistHiddenReleasesDidChange";

// Only the setter below and a validated import (App/About/Backup.m) write the key, so its shape is taken as given:
// list cells read it on every layout pass.
NSDictionary<NSString *, NSDictionary<NSString *, NSArray<NSString *> *> *> *SGRArtistHiddenReleases(void) {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:SGRKeyArtistHiddenReleases] ?: @{};
}

BOOL SGRArtistReleaseHidden(NSString *artistURI, NSString *albumURI) {
    return artistURI && albumURI && SGRArtistHiddenReleases()[artistURI][albumURI] != nil;
}

void SGRArtistSetReleaseHidden(NSString *artistURI, NSString *albumURI, NSString *title, NSString *artistName, BOOL hidden) {
    if (!SGSpotifyValidURI(artistURI, @"artist") || !SGSpotifyValidURI(albumURI, @"album")) return;
    NSMutableDictionary *all = [SGRArtistHiddenReleases() mutableCopy];
    NSMutableDictionary *releases = [all[artistURI] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (hidden) releases[albumURI] = @[title ?: @"", artistName ?: @""];
    else [releases removeObjectForKey:albumURI];
    all[artistURI] = releases.count ? releases : nil;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (all.count) [defaults setObject:all forKey:SGRKeyArtistHiddenReleases];
    else [defaults removeObjectForKey:SGRKeyArtistHiddenReleases];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRArtistHiddenReleasesDidChange object:nil];
}

@interface SGRReleaseHold : NSObject <UIGestureRecognizerDelegate>
@property (nonatomic, copy) SGRHeldRelease held;
@end

@implementation SGRReleaseHold
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)hold shouldReceiveTouch:(UITouch *)touch {
    NSString *artist;
    return self.held((UICollectionViewCell *)hold.view, &artist, NULL, NULL) != nil;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)hold shouldBeRequiredToFailByGestureRecognizer:(UIGestureRecognizer *)other {
    NSString *artist;
    return [other isKindOfClass:UILongPressGestureRecognizer.class] && [other.view isDescendantOfView:hold.view] &&
           self.held((UICollectionViewCell *)hold.view, &artist, NULL, NULL);
}

- (void)held:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan) return;
    UICollectionViewCell *cell = (UICollectionViewCell *)hold.view;
    NSString *artist, *title, *name;
    NSString *album = self.held(cell, &artist, &title, &name);
    UIViewController *top = SGTopController();
    if (!album || !top) return;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title
        message:SGL(@"settings.artist.hidden_releases.hide.message", @"Only on this artist’s page and its Show all list. Bring it back in Screens › Artists › Hidden releases.")
        preferredStyle:UIAlertControllerStyleActionSheet];
    [sheet addAction:[UIAlertAction actionWithTitle:SGL(@"settings.artist.hidden_releases.hide.action", @"Hide release")
                                              style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        SGRArtistSetReleaseHidden(artist, album, title, name, YES);
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:SGL(@"common.cancel", @"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = cell;
    sheet.popoverPresentationController.sourceRect = cell.bounds;
    SGPresentDark(sheet);
    [top presentViewController:sheet animated:YES completion:nil];
}
@end

void SGRArtistAddReleaseHold(UICollectionViewCell *cell, SGRHeldRelease held) {
    SGRReleaseHold *handler = [SGRReleaseHold new];
    handler.held = held;
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:handler action:@selector(held:)];
    hold.delegate = handler;
    hold.delaysTouchesEnded = NO;
    [cell addGestureRecognizer:hold];
    // The recognizer keeps its target weakly.
    static char handlerKey;
    objc_setAssociatedObject(hold, &handlerKey, handler, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
