#ifndef SG_AUTOMIX_DUAL_DECK_H
#define SG_AUTOMIX_DUAL_DECK_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#ifdef __OBJC__
#import <Foundation/Foundation.h>
#endif

#ifdef __cplusplus
#include <vector>
#include <memory>
#include <cmath>
#include <algorithm>

extern "C" {
#endif

static const float kSGAutoMixSoftClipThreshold = 0.8413951416f; /* -1.5 dBFS */
static const float kSGAutoMixSoftClipCeiling   = 0.9660508789f; /* -0.3 dBFS */
static const double kSGAutoMixIsolatorLowHz    = 140.0;
static const double kSGAutoMixIsolatorHighHz   = 3500.0;
static const double kSGAutoMixBassSwapMinSec   = 0.035;
static const double kSGAutoMixBassSwapMaxSec   = 0.050;
static const double kSGAutoMixBassSwapDefSec   = 0.042;

typedef struct SGAutoMixDeckGains {
    float lowA;
    float midA;
    float highA;
    float lowB;
    float midB;
    float highB;
} SGAutoMixDeckGains;

/// Computes raised-cosine bass-swap gains for progress in [0, 1] with a -1.5 dB midpoint dip.
void SGAutoMixComputeBassSwapGains(float progress, float *outGainA, float *outGainB);

/// Zero-latency cubic soft-clipper: bit-exact passthrough <= -1.5 dBFS, C1 cubic to -0.3 dBFS ceiling.
float SGAutoMixSoftClipSample(float x);

/// In-place block soft-clipper.
void SGAutoMixSoftClipBuffer(float *samples, size_t count);

#ifdef __cplusplus
}

/// Topology A LR4 3-band stereo isolator (140 Hz & 3.5 kHz) with AP2 @ 3.5 kHz phase alignment on Low.
class SGAutoMixIsolator3Band {
public:
    SGAutoMixIsolator3Band();
    ~SGAutoMixIsolator3Band();

    SGAutoMixIsolator3Band(const SGAutoMixIsolator3Band &) = delete;
    SGAutoMixIsolator3Band &operator=(const SGAutoMixIsolator3Band &) = delete;

    void configure(double sampleRate, size_t maxBlockFrames = 4096);
    void reset();
    double sampleRate() const { return sampleRate_; }

    /// Splits stereo input into phase-aligned Low, Mid, and High bands (zero allocations if frames <= maxBlockFrames).
    void processBlock(const float *inL, const float *inR,
                      float *lowL, float *lowR,
                      float *midL, float *midR,
                      float *highL, float *highR,
                      size_t frames);

    /// Splits and recombines stereo input with per-band gains.
    void processMixBlock(const float *inL, const float *inR,
                         float *outL, float *outR,
                         size_t frames,
                         float lowGain, float midGain, float highGain);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
    double sampleRate_ = 0.0;
    size_t maxBlockFrames_ = 0;
};

/// Stateful per-sample raised-cosine bass swap (clamped to 35-50 ms).
class SGAutoMixBassSwapState {
public:
    void configure(double sampleRate);
    void reset();
    void trigger(double durationSec = kSGAutoMixBassSwapDefSec);

    bool isActive() const { return active_; }
    bool isComplete() const { return complete_; }
    double progress() const;

    void nextSampleGains(float *outGainA, float *outGainB);

private:
    double sampleRate_ = 44100.0;
    size_t totalSamples_ = 1852;
    size_t elapsedSamples_ = 0;
    bool active_ = false;
    bool complete_ = false;
};

/// Wrapper around MIT Signalsmith Stretch with fractional sample accumulator and latency compensation.
class SGAutoMixTimeStretcher {
public:
    typedef void (*SourceReadFn)(void *ctx, int64_t startFrame, float *outL, float *outR, size_t frames);

    SGAutoMixTimeStretcher();
    ~SGAutoMixTimeStretcher();

    SGAutoMixTimeStretcher(const SGAutoMixTimeStretcher &) = delete;
    SGAutoMixTimeStretcher &operator=(const SGAutoMixTimeStretcher &) = delete;

    void configure(double sampleRate, size_t maxBlockFrames = 4096);
    void reset();

    double sampleRate() const { return sampleRate_; }
    int inputLatency() const;
    int outputLatency() const;
    double deckBFrame() const { return deckBFrame_; }
    int64_t sourceReadCursor() const { return sourceReadCursor_; }
    double accumulatorResidual() const { return inputFracAccum_; }

    /// Computes exact integer input frames for `outFrames` at `rate` using fractional accumulator (error <= 0.5 sample).
    int advanceInputFrames(size_t outFrames, double rate);

    /// Pre-pads `inputLatency()` and drops `outputLatency()` so the next `process()` output aligns to `startFrame`.
    void prime(SourceReadFn readFn, void *ctx, int64_t startFrame, double rate);

    /// Renders `outFrames` stereo frames at `rate` (zero heap allocations for outFrames <= maxBlockFrames).
    void process(SourceReadFn readFn, void *ctx, float *outL, float *outR, size_t outFrames, double rate);

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
    double sampleRate_ = 0.0;
    size_t maxBlockFrames_ = 0;
    double inputFracAccum_ = 0.0;
    double deckBFrame_ = 0.0;
    int64_t sourceReadCursor_ = 0;
};

/// Dual-deck mixer combining Topology A isolators, 35-50 ms bass swap, and cubic soft-clipper.
class SGAutoMixDualDeckEngine {
public:
    SGAutoMixDualDeckEngine();
    ~SGAutoMixDualDeckEngine();

    SGAutoMixDualDeckEngine(const SGAutoMixDualDeckEngine &) = delete;
    SGAutoMixDualDeckEngine &operator=(const SGAutoMixDualDeckEngine &) = delete;

    void configure(double sampleRate, size_t maxBlockFrames = 4096);
    void reset();

    void triggerBassSwap(double durationSec = kSGAutoMixBassSwapDefSec);
    bool isBassSwapActive() const { return bassSwap_.isActive(); }
    bool isBassSwapComplete() const { return bassSwap_.isComplete(); }

    SGAutoMixIsolator3Band &isolatorA() { return isolatorA_; }
    SGAutoMixIsolator3Band &isolatorB() { return isolatorB_; }
    SGAutoMixTimeStretcher &stretcherA() { return stretcherA_; }
    SGAutoMixTimeStretcher &stretcherB() { return stretcherB_; }

    void renderBlock(const float *deckAL, const float *deckAR,
                     const float *deckBL, const float *deckBR,
                     float *outL, float *outR,
                     size_t frames,
                     const SGAutoMixDeckGains &gains,
                     bool enableSoftClip);

private:
    SGAutoMixIsolator3Band isolatorA_;
    SGAutoMixIsolator3Band isolatorB_;
    SGAutoMixBassSwapState bassSwap_;
    SGAutoMixTimeStretcher stretcherA_;
    SGAutoMixTimeStretcher stretcherB_;
    std::vector<float> lowAL_, lowAR_, midAL_, midAR_, highAL_, highAR_;
    std::vector<float> lowBL_, lowBR_, midBL_, midBR_, highBL_, highBR_;
    size_t maxBlockFrames_ = 0;
};

#endif /* __cplusplus */

#ifdef __OBJC__

@interface SGAutoMixDualDeck : NSObject

@property (nonatomic, readonly) double sampleRate;
@property (nonatomic, readonly) int stretcherInputLatency;
@property (nonatomic, readonly) int stretcherOutputLatency;
@property (nonatomic, readonly) double deckBFrame;
@property (nonatomic, readonly, getter=isBassSwapActive) BOOL bassSwapActive;
@property (nonatomic, readonly, getter=isBassSwapComplete) BOOL bassSwapComplete;

- (instancetype)initWithSampleRate:(double)sampleRate maxBlockFrames:(NSUInteger)maxBlockFrames;
- (void)configureWithSampleRate:(double)sampleRate maxBlockFrames:(NSUInteger)maxBlockFrames;
- (void)reset;
- (void)triggerBassSwapWithDuration:(double)durationSec;

- (void)renderBlockWithDeckAL:(const float *)deckAL
                       deckAR:(const float *)deckAR
                       deckBL:(const float *)deckBL
                       deckBR:(const float *)deckBR
                         outL:(float *)outL
                         outR:(float *)outR
                       frames:(NSUInteger)frames
                        gains:(SGAutoMixDeckGains)gains
               enableSoftClip:(BOOL)enableSoftClip;

@end

#endif /* __OBJC__ */

#endif /* SG_AUTOMIX_DUAL_DECK_H */
