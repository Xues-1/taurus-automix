#import <Foundation/Foundation.h>

// Main thread. NO leaves the caller on Spotify's/system volume path.
BOOL SGRConnectReadVolume(double *value);
BOOL SGRConnectSetVolume(double value);
extern NSNotificationName const SGRConnectVolumeChangedNotification;
#define SGRConnectEntityChanged @"SGRConnectEntityChanged"
// YES suppresses local playback UI even when the remote entity is missing or the provider ABI is invalid.
BOOL SGRConnectObserve(id *remoteEntity);
id SGRRemoteConnectEntity(void);
