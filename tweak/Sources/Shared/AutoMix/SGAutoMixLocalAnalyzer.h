#ifndef SG_AUTOMIX_LOCAL_ANALYZER_H
#define SG_AUTOMIX_LOCAL_ANALYZER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define SG_AUTOMIX_LOCAL_MAX_BEATS 512
#define SG_AUTOMIX_LOCAL_MAX_VOCAL_SEGMENTS 64
#define SG_AUTOMIX_LOCAL_SAMPLE_RATE 22050.0

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    double startSeconds;
    double endSeconds;
    double confidence;
} SGAutoMixVocalSegment;

typedef struct {
    bool valid;
    double durationSeconds;
    double sampleRate;

    // Tempo & beatgrid
    double bpm;
    double bpmConfidence;
    double firstBeatSeconds;
    double beatPeriodSeconds;
    size_t introBeatCount;
    double introBeats[SG_AUTOMIX_LOCAL_MAX_BEATS];
    size_t outroBeatCount;
    double outroBeats[SG_AUTOMIX_LOCAL_MAX_BEATS];

    // Loudness (BS.1770-4 gated LUFS & window RMS)
    double integratedLUFS;   // NAN if no blocks pass the -70 LUFS gate
    double truePeakDBFS;
    double introRMSdBFS;
    double outroRMSdBFS;

    // Vocal activity (300 Hz - 3.4 kHz + pitch continuity + 4-8 Hz vibrato)
    double introVocalRatio;
    double outroVocalRatio;
    double introVocalStartSeconds; // -1.0 if none detected in intro window
    double outroVocalEndSeconds;   // -1.0 if none detected in outro window
    size_t vocalSegmentCount;
    SGAutoMixVocalSegment vocalSegments[SG_AUTOMIX_LOCAL_MAX_VOCAL_SEGMENTS];

    // Beat-aligned cue recommendations
    double recommendedMixInSeconds;
    double recommendedMixOutSeconds;

    // Telemetry
    double analysisDurationMs;
} SGAutoMixLocalAnalysis;

typedef struct {
    const float *samples;
    size_t frameCount;
    double startSeconds;
} SGAutoMixPCMWindow;

/// Analyzes pre-decoded mono PCM windows at `sampleRate` (typically 22050 Hz).
bool SGAutoMixAnalyzePCMWindows(const SGAutoMixPCMWindow *windows,
                                size_t windowCount,
                                double totalDurationSeconds,
                                double sampleRate,
                                double referenceBPM,
                                SGAutoMixLocalAnalysis *outAnalysis);

/// Symmetric octave folding ([0.5, 1.0, 2.0] within [55, 190] BPM) against referenceBPM.
/// Returns the folded BPM; optionally outputs the multiplier and symmetric tempo delta.
double SGAutoMixFoldBPMToReference(double estimatedBPM,
                                   double referenceBPM,
                                   double *outFoldMultiplier,
                                   double *outDelta);

#ifdef __cplusplus
}
#endif

#ifdef __OBJC__
#import <Foundation/Foundation.h>

@interface SGAutoMixLocalAnalyzer : NSObject

+ (BOOL)analyzeFileURL:(NSURL *)fileURL
          referenceBPM:(double)referenceBPM
                result:(SGAutoMixLocalAnalysis *)outResult;

+ (void)analyzeFileURL:(NSURL *)fileURL
          referenceBPM:(double)referenceBPM
            completion:(void (^)(BOOL success, SGAutoMixLocalAnalysis result))completion;

@end
#endif

#endif // SG_AUTOMIX_LOCAL_ANALYZER_H
