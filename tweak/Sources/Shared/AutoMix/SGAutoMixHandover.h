#ifndef SG_AUTOMIX_HANDOVER_H
#define SG_AUTOMIX_HANDOVER_H

#include <stddef.h>
#include <stdint.h>
#include <stdbool.h>

#ifdef __cplusplus
#include <atomic>
#include <cmath>
#include <algorithm>

extern "C" {
#endif

static const float  kSGAutoMixHandoverMinRMS           = 0.0031622777f; /* -50 dBFS */
static const float  kSGAutoMixHandoverMinNCC           = 0.72f;
static const float  kSGAutoMixHandoverMinSidelobeRatio = 1.35f;
static const double kSGAutoMixHandoverMicroFadeSec     = 0.010;
static const double kSGAutoMixHandoverFallbackFadeSec  = 0.120;
static const double kSGAutoMixHandoverMaxCoastSec      = 0.450;
static const double kSGAutoMixHandoverAbortFadeSec     = 0.015;

typedef struct SGAutoMixHandoverMatch {
    bool locked;
    int bestLagSamples;
    float ncc;
    float sidelobeRatio;
    float templateRMS;
    float windowRMS;
    double fadeDurationSec;
} SGAutoMixHandoverMatch;

/// Pre-whitened (1st-order difference) 4x-decimated cross-correlation with +/-8 full-rate refinement.
SGAutoMixHandoverMatch SGAutoMixMatchHandover(const float *templateMono, size_t templateLen,
                                              const float *windowMono, size_t windowLen,
                                              double sampleRate);

/// Cosine crossfade gains for 5 ms entry, 10 ms handover micro-fade, and 15 ms abort fade-back.
void SGAutoMixCosineFadeGains(float progress, float *outGainA, float *outGainB);

/// Equal-power crossfade gains for 120 ms fallback.
void SGAutoMixEqualPowerFadeGains(float progress, float *outGainA, float *outGainB);

#ifdef __cplusplus
}

/// Lock-free atomic epoch abort controller for 15 ms emergency fade-back on scrub/skip/Sing/route change.
class SGAutoMixAbortState {
public:
    uint64_t bumpEpoch() {
        return epoch_.fetch_add(1, std::memory_order_acq_rel) + 1;
    }

    uint64_t currentEpoch() const {
        return epoch_.load(std::memory_order_acquire);
    }

    void beginBlend(uint64_t expectedEpoch, double sampleRate) {
        activeEpoch_ = expectedEpoch;
        sampleRate_ = std::max(8000.0, sampleRate);
        abortFadeTotal_ = std::max<size_t>(1, static_cast<size_t>(std::llround(kSGAutoMixHandoverAbortFadeSec * sampleRate_)));
        abortFadeElapsed_ = 0;
        inBlend_ = true;
        aborting_ = false;
    }

    void clearBlend() {
        inBlend_ = false;
        aborting_ = false;
        abortFadeElapsed_ = 0;
    }

    bool isAborting() const { return aborting_; }
    size_t abortFadeTotalSamples() const { return abortFadeTotal_; }

    /// Returns true if currently aborting. Sets *outShouldFlushRings = true once when the 15 ms fade finishes.
    bool checkOrStartAbort(bool *outShouldFlushRings) {
        if (outShouldFlushRings) *outShouldFlushRings = false;
        if (!inBlend_) return false;
        if (!aborting_) {
            const uint64_t cur = epoch_.load(std::memory_order_acquire);
            if (cur != activeEpoch_) {
                aborting_ = true;
                abortFadeElapsed_ = 0;
            }
        }
        if (aborting_ && abortFadeElapsed_ >= abortFadeTotal_) {
            inBlend_ = false;
            aborting_ = false;
            if (outShouldFlushRings) *outShouldFlushRings = true;
            return false;
        }
        return aborting_;
    }

    /// Returns blend mix factor ramping smoothly from 1.0 (blend) -> 0.0 (native passthrough) over 15 ms.
    float nextAbortMixFactor() {
        if (!aborting_) return inBlend_ ? 1.0f : 0.0f;
        const float p = std::min(1.0f, static_cast<float>(abortFadeElapsed_) / static_cast<float>(abortFadeTotal_));
        ++abortFadeElapsed_;
        const float piF = 3.14159265358979323846f;
        return 0.5f * (1.0f + std::cos(piF * p));
    }

private:
    std::atomic<uint64_t> epoch_{0};
    uint64_t activeEpoch_ = 0;
    double sampleRate_ = 48000.0;
    size_t abortFadeTotal_ = 720;
    size_t abortFadeElapsed_ = 0;
    bool inBlend_ = false;
    bool aborting_ = false;
};

#endif /* __cplusplus */

#endif /* SG_AUTOMIX_HANDOVER_H */
