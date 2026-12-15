#import "SGMusicSpectrum.h"

void SGMusicSpectrumAddReader(void) {}
void SGMusicSpectrumRemoveReader(void) {}

uint64_t SGMusicSpectrumReadings(void) {
    return 0;
}

BOOL SGMusicSpectrumReading(uint64_t index, float levels[3]) {
    (void)index;
    (void)levels;
    return NO;
}
