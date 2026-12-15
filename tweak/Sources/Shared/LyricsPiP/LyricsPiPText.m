#import "LyricsPiPText.h"
#import "Shared/Lyrics/KaraokeTiming.h"

SGLyricsPiPTextKind SGLyricsPiPTextFor(NSArray<SGKaraokeLine *> *lines, NSInteger positionMs,
                                       NSString **current, NSString **next, SGKaraokeLine **selected,
                                       NSInteger *intervalStartMs, NSInteger *nextBoundaryMs) {
    SGLyricsPiPTextKind kind = SGLyricsPiPTextNoLyrics;
    SGKaraokeLine *source = nil;
    NSInteger startBoundary = NSIntegerMin;
    NSInteger boundary = NSIntegerMax;
    NSString *shown = @"", *following = @"";
    if (lines && !lines.count) {
        kind = SGLyricsPiPTextInstrumental;
    } else if (lines.count) {
        BOOL timed = SGKaraokePublishedTiming(lines) != SGKaraokeTimingNone;
        if (timed && !lines.lastObject.start) {
            timed = NO;
            for (SGKaraokeLine *line in lines) if (line.end > 0 || line.start > 0) { timed = YES; break; }
        }
        if (!timed) {
            kind = SGLyricsPiPTextUntimed;
            source = lines.firstObject;
            shown = SGKaraokeLineText(lines.firstObject);
        } else {
            NSInteger index = SGKaraokeLeadLine(lines, positionMs);
            SGKaraokeLine *line = index >= 0 ? lines[index] : nil;
            if (index >= 0) {
                startBoundary = line.start;
                for (NSInteger j = 0; j < index; j++) {
                    NSInteger prevStart = lines[j].start;
                    if (prevStart > startBoundary) startBoundary = prevStart;
                    NSInteger prevEnd = SGKaraokeSungEnd(lines[j]);
                    if (prevEnd > startBoundary) startBoundary = prevEnd;
                }
            }
            // LeadLine keeps the last line between verses and after the song's final lyric. Only a word-timed
            // line's end is the source's; a line-timed one's is an estimate (KaraokeTiming.m timedLine) that
            // can run out mid-note, and its breaks come as their own empty or ♪ lines.
            NSString *rawText = line ? SGKaraokeLineText(line) : nil;
            BOOL hasLineText = rawText.length && ![rawText isEqualToString:@"♪"];
            NSInteger end = line ? MAX(line.end, line.words.lastObject.end) : 0;
            BOOL over = line != nil && line.timing == SGKaraokeTimingWords && positionMs > end;
            if (over && hasLineText && end < NSIntegerMax && end + 1 > startBoundary) startBoundary = end + 1;
            NSString *text = line && !over ? rawText : @"♪";
            if (index + 1 < (NSInteger)lines.count) {
                SGKaraokeLine *nextLine = lines[index + 1];
                following = SGKaraokeLineText(nextLine);
                boundary = line ? MAX(nextLine.start, SGKaraokeSungEnd(line)) : nextLine.start;
            }
            if (!text.length || [text isEqualToString:@"♪"]) {
                kind = SGLyricsPiPTextInstrumental;
            } else {
                kind = SGLyricsPiPTextLine;
                shown = text;
                source = line;
                if (line.timing == SGKaraokeTimingWords && end < NSIntegerMax) boundary = MIN(boundary, end + 1);
            }
        }
    }
    if (current) *current = shown ?: @"";
    if (next) *next = following ?: @"";
    if (selected) *selected = source;
    if (intervalStartMs) *intervalStartMs = startBoundary;
    if (nextBoundaryMs) *nextBoundaryMs = boundary;
    return kind;
}
