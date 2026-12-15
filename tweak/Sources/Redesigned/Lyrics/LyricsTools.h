// The redesign's lyrics tools, opened from the lyrics' corner menu (SGRKaraokeView.m):
//   - Sync: per-track timing offset sheet
//   - Search Lyrics: manual search across LRCLIB & ALSong
//   - Edit Lyrics: line-by-line lyrics editor & local save
//   - Keep screen on / Full-rate lyrics toggles
#import <UIKit/UIKit.h>

@class SGModRow;

void SGRShowLyricsSync(NSString *trackID);
void SGRShowLyricsSearch(NSString *trackID);
void SGRShowLyricsEditor(NSString *trackID);
NSString *SGRLyricsSyncSummary(NSString *trackID);
UIAction *SGRLyricsSearchAction(NSString *trackID);

#define SGRKeyLyricsKeepAwake @"spotifyglass.redesign.lyrics.keepAwake"
#define SGRKeyLyricsFullRate @"spotifyglass.redesign.lyrics.fullRate"
BOOL SGRLyricsKeepAwakeOn(void);
void SGRLyricsHoldAwake(id holder, BOOL hold);
SGModRow *SGRLyricsKeepAwakeRow(void);
SGModRow *SGRLyricsFullRateRow(void);
