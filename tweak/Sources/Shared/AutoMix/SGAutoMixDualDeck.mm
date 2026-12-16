#ifdef __OBJC__
#import "SGAutoMixDualDeck.h"
#else
#include "SGAutoMixDualDeck.h"
#endif

#include <signalsmith-stretch.h>
#include <math.h>
#include <string.h>
#include <algorithm>
#include <cmath>
#include <vector>

#if defined(__APPLE__)
#include <Accelerate/Accelerate.h>
#endif

namespace {

static constexpr double kPi = 3.14159265358979323846;
static constexpr double kSqrtHalf = 0.70710678118654752440;

enum class BiquadKind {
    LowPass,
    HighPass,
    AllPass
};

struct BiquadCoeffs {
    double b0, b1, b2, a1, a2;
};

BiquadCoeffs makeRBJBiquad(BiquadKind kind, double f0, double sampleRate, double q) {
    const double clampedFs = std::max(1000.0, sampleRate);
    const double clampedF0 = std::min(std::max(1.0, f0), 0.49 * clampedFs);
    const double w0 = 2.0 * kPi * clampedF0 / clampedFs;
    const double cosW0 = std::cos(w0);
    const double sinW0 = std::sin(w0);
    const double alpha = sinW0 / (2.0 * q);
    const double invA0 = 1.0 / (1.0 + alpha);

    BiquadCoeffs c{};
    switch (kind) {
        case BiquadKind::LowPass: {
            const double oneMinusCos = 1.0 - cosW0;
            c.b0 = (0.5 * oneMinusCos) * invA0;
            c.b1 = oneMinusCos * invA0;
            c.b2 = c.b0;
            break;
        }
        case BiquadKind::HighPass: {
            const double onePlusCos = 1.0 + cosW0;
            c.b0 = (0.5 * onePlusCos) * invA0;
            c.b1 = (-onePlusCos) * invA0;
            c.b2 = c.b0;
            break;
        }
        case BiquadKind::AllPass: {
            c.b0 = (1.0 - alpha) * invA0;
            c.b1 = (-2.0 * cosW0) * invA0;
            c.b2 = (1.0 + alpha) * invA0;
            break;
        }
    }
    c.a1 = (-2.0 * cosW0) * invA0;
    c.a2 = (1.0 - alpha) * invA0;
    return c;
}

#if !defined(__APPLE__)
struct TDF2Section {
    BiquadCoeffs c{};
    double s1 = 0.0;
    double s2 = 0.0;

    void reset() {
        s1 = 0.0;
        s2 = 0.0;
    }

    inline float processSample(float x) {
        const double xd = static_cast<double>(x);
        const double y = c.b0 * xd + s1;
        s1 = c.b1 * xd - c.a1 * y + s2;
        s2 = c.b2 * xd - c.a2 * y;
        return static_cast<float>(y);
    }
};

template <size_t N>
void runCascade(TDF2Section (&sections)[N], const float *in, float *out, size_t frames) {
    for (size_t i = 0; i < frames; ++i) {
        double v = static_cast<double>(in[i]);
        for (size_t s = 0; s < N; ++s) {
            const BiquadCoeffs &c = sections[s].c;
            const double y = c.b0 * v + sections[s].s1;
            sections[s].s1 = c.b1 * v - c.a1 * y + sections[s].s2;
            sections[s].s2 = c.b2 * v - c.a2 * y;
            v = y;
        }
        out[i] = static_cast<float>(v);
    }
}
#endif

} // namespace

extern "C" void SGAutoMixComputeBassSwapGains(float progress, float *outGainA, float *outGainB) {
    const float p = std::min(1.0f, std::max(0.0f, progress));
    const float piF = static_cast<float>(kPi);
    const float s = 0.5f * (1.0f - std::cos(piF * p));
    const float sinPiP = std::sin(piF * p);
    const float dMid = kSGAutoMixSoftClipThreshold; /* 10^(-1.5 / 20) */
    const float dip = 1.0f - (1.0f - dMid) * (sinPiP * sinPiP);

    if (outGainA) {
        *outGainA = (1.0f - s) * dip;
    }
    if (outGainB) {
        *outGainB = s * dip;
    }
}

extern "C" float SGAutoMixSoftClipSample(float x) {
    const float ax = std::fabs(x);
    if (ax <= kSGAutoMixSoftClipThreshold) {
        return x;
    }
    const float span = 1.5f * (kSGAutoMixSoftClipCeiling - kSGAutoMixSoftClipThreshold);
    const float u = (ax - kSGAutoMixSoftClipThreshold) / span;
    if (u >= 1.0f) {
        return std::copysign(kSGAutoMixSoftClipCeiling, x);
    }
    const float shaped = kSGAutoMixSoftClipThreshold + span * (u - (u * u * u) * (1.0f / 3.0f));
    return std::copysign(shaped, x);
}

extern "C" void SGAutoMixSoftClipBuffer(float *samples, size_t count) {
    if (!samples) return;
    for (size_t i = 0; i < count; ++i) {
        samples[i] = SGAutoMixSoftClipSample(samples[i]);
    }
}

// MARK: - SGAutoMixIsolator3Band

struct SGAutoMixIsolator3Band::Impl {
#if defined(__APPLE__)
    vDSP_biquad_Setup lowSetup = nullptr;     // M = 3: LP2_140, LP2_140, AP2_3500
    vDSP_biquad_Setup midHighSetup = nullptr; // M = 2: HP2_140, HP2_140
    vDSP_biquad_Setup midSetup = nullptr;     // M = 2: LP2_3500, LP2_3500
    vDSP_biquad_Setup highSetup = nullptr;    // M = 2: HP2_3500, HP2_3500

    float delayLowL[2 * 3 + 2] = {};
    float delayLowR[2 * 3 + 2] = {};
    float delayMidHighL[2 * 2 + 2] = {};
    float delayMidHighR[2 * 2 + 2] = {};
    float delayMidL[2 * 2 + 2] = {};
    float delayMidR[2 * 2 + 2] = {};
    float delayHighL[2 * 2 + 2] = {};
    float delayHighR[2 * 2 + 2] = {};

    ~Impl() {
        destroySetups();
    }

    void destroySetups() {
        if (lowSetup) { vDSP_biquad_DestroySetup(lowSetup); lowSetup = nullptr; }
        if (midHighSetup) { vDSP_biquad_DestroySetup(midHighSetup); midHighSetup = nullptr; }
        if (midSetup) { vDSP_biquad_DestroySetup(midSetup); midSetup = nullptr; }
        if (highSetup) { vDSP_biquad_DestroySetup(highSetup); highSetup = nullptr; }
    }
#else
    TDF2Section lowL[3]{};
    TDF2Section lowR[3]{};
    TDF2Section midHighL[2]{};
    TDF2Section midHighR[2]{};
    TDF2Section midL[2]{};
    TDF2Section midR[2]{};
    TDF2Section highL[2]{};
    TDF2Section highR[2]{};
#endif

    std::vector<float> midHighBufL;
    std::vector<float> midHighBufR;
    std::vector<float> scratchLowL, scratchLowR;
    std::vector<float> scratchMidL, scratchMidR;
    std::vector<float> scratchHighL, scratchHighR;
};

SGAutoMixIsolator3Band::SGAutoMixIsolator3Band()
    : impl_(std::make_unique<Impl>()) {}

SGAutoMixIsolator3Band::~SGAutoMixIsolator3Band() = default;

void SGAutoMixIsolator3Band::configure(double sampleRate, size_t maxBlockFrames) {
    sampleRate_ = std::max(8000.0, sampleRate);
    maxBlockFrames_ = std::max<size_t>(1, maxBlockFrames);

    const BiquadCoeffs lp140  = makeRBJBiquad(BiquadKind::LowPass,  kSGAutoMixIsolatorLowHz,  sampleRate_, kSqrtHalf);
    const BiquadCoeffs hp140  = makeRBJBiquad(BiquadKind::HighPass, kSGAutoMixIsolatorLowHz,  sampleRate_, kSqrtHalf);
    const BiquadCoeffs lp3500 = makeRBJBiquad(BiquadKind::LowPass,  kSGAutoMixIsolatorHighHz, sampleRate_, kSqrtHalf);
    const BiquadCoeffs hp3500 = makeRBJBiquad(BiquadKind::HighPass, kSGAutoMixIsolatorHighHz, sampleRate_, kSqrtHalf);
    const BiquadCoeffs ap3500 = makeRBJBiquad(BiquadKind::AllPass,  kSGAutoMixIsolatorHighHz, sampleRate_, kSqrtHalf);

#if defined(__APPLE__)
    impl_->destroySetups();
    const double lowCoeffs[15] = {
        lp140.b0,  lp140.b1,  lp140.b2,  lp140.a1,  lp140.a2,
        lp140.b0,  lp140.b1,  lp140.b2,  lp140.a1,  lp140.a2,
        ap3500.b0, ap3500.b1, ap3500.b2, ap3500.a1, ap3500.a2
    };
    const double midHighCoeffs[10] = {
        hp140.b0, hp140.b1, hp140.b2, hp140.a1, hp140.a2,
        hp140.b0, hp140.b1, hp140.b2, hp140.a1, hp140.a2
    };
    const double midCoeffs[10] = {
        lp3500.b0, lp3500.b1, lp3500.b2, lp3500.a1, lp3500.a2,
        lp3500.b0, lp3500.b1, lp3500.b2, lp3500.a1, lp3500.a2
    };
    const double highCoeffs[10] = {
        hp3500.b0, hp3500.b1, hp3500.b2, hp3500.a1, hp3500.a2,
        hp3500.b0, hp3500.b1, hp3500.b2, hp3500.a1, hp3500.a2
    };
    impl_->lowSetup = vDSP_biquad_CreateSetup(lowCoeffs, 3);
    impl_->midHighSetup = vDSP_biquad_CreateSetup(midHighCoeffs, 2);
    impl_->midSetup = vDSP_biquad_CreateSetup(midCoeffs, 2);
    impl_->highSetup = vDSP_biquad_CreateSetup(highCoeffs, 2);
#else
    impl_->lowL[0].c = lp140;  impl_->lowL[1].c = lp140;  impl_->lowL[2].c = ap3500;
    impl_->lowR[0].c = lp140;  impl_->lowR[1].c = lp140;  impl_->lowR[2].c = ap3500;
    impl_->midHighL[0].c = hp140;  impl_->midHighL[1].c = hp140;
    impl_->midHighR[0].c = hp140;  impl_->midHighR[1].c = hp140;
    impl_->midL[0].c = lp3500; impl_->midL[1].c = lp3500;
    impl_->midR[0].c = lp3500; impl_->midR[1].c = lp3500;
    impl_->highL[0].c = hp3500; impl_->highL[1].c = hp3500;
    impl_->highR[0].c = hp3500; impl_->highR[1].c = hp3500;
#endif

    impl_->midHighBufL.resize(maxBlockFrames_);
    impl_->midHighBufR.resize(maxBlockFrames_);
    impl_->scratchLowL.resize(maxBlockFrames_);
    impl_->scratchLowR.resize(maxBlockFrames_);
    impl_->scratchMidL.resize(maxBlockFrames_);
    impl_->scratchMidR.resize(maxBlockFrames_);
    impl_->scratchHighL.resize(maxBlockFrames_);
    impl_->scratchHighR.resize(maxBlockFrames_);

    reset();
}

void SGAutoMixIsolator3Band::reset() {
#if defined(__APPLE__)
    memset(impl_->delayLowL, 0, sizeof(impl_->delayLowL));
    memset(impl_->delayLowR, 0, sizeof(impl_->delayLowR));
    memset(impl_->delayMidHighL, 0, sizeof(impl_->delayMidHighL));
    memset(impl_->delayMidHighR, 0, sizeof(impl_->delayMidHighR));
    memset(impl_->delayMidL, 0, sizeof(impl_->delayMidL));
    memset(impl_->delayMidR, 0, sizeof(impl_->delayMidR));
    memset(impl_->delayHighL, 0, sizeof(impl_->delayHighL));
    memset(impl_->delayHighR, 0, sizeof(impl_->delayHighR));
#else
    for (auto &s : impl_->lowL) s.reset();
    for (auto &s : impl_->lowR) s.reset();
    for (auto &s : impl_->midHighL) s.reset();
    for (auto &s : impl_->midHighR) s.reset();
    for (auto &s : impl_->midL) s.reset();
    for (auto &s : impl_->midR) s.reset();
    for (auto &s : impl_->highL) s.reset();
    for (auto &s : impl_->highR) s.reset();
#endif
}

void SGAutoMixIsolator3Band::processBlock(const float *inL, const float *inR,
                                          float *lowL, float *lowR,
                                          float *midL, float *midR,
                                          float *highL, float *highR,
                                          size_t frames) {
    if (frames == 0 || sampleRate_ <= 0.0 || impl_->midHighBufL.empty()) return;

    const size_t cap = impl_->midHighBufL.size();
    for (size_t offset = 0; offset < frames; offset += cap) {
        const size_t chunk = std::min(cap, frames - offset);
        float *mhL = impl_->midHighBufL.data();
        float *mhR = impl_->midHighBufR.data();

#if defined(__APPLE__)
        const vDSP_Length n = static_cast<vDSP_Length>(chunk);
        vDSP_biquad(impl_->lowSetup, impl_->delayLowL, inL + offset, 1, lowL + offset, 1, n);
        vDSP_biquad(impl_->lowSetup, impl_->delayLowR, inR + offset, 1, lowR + offset, 1, n);

        vDSP_biquad(impl_->midHighSetup, impl_->delayMidHighL, inL + offset, 1, mhL, 1, n);
        vDSP_biquad(impl_->midHighSetup, impl_->delayMidHighR, inR + offset, 1, mhR, 1, n);

        vDSP_biquad(impl_->midSetup, impl_->delayMidL, mhL, 1, midL + offset, 1, n);
        vDSP_biquad(impl_->midSetup, impl_->delayMidR, mhR, 1, midR + offset, 1, n);

        vDSP_biquad(impl_->highSetup, impl_->delayHighL, mhL, 1, highL + offset, 1, n);
        vDSP_biquad(impl_->highSetup, impl_->delayHighR, mhR, 1, highR + offset, 1, n);
#else
        runCascade(impl_->lowL, inL + offset, lowL + offset, chunk);
        runCascade(impl_->lowR, inR + offset, lowR + offset, chunk);

        runCascade(impl_->midHighL, inL + offset, mhL, chunk);
        runCascade(impl_->midHighR, inR + offset, mhR, chunk);

        runCascade(impl_->midL, mhL, midL + offset, chunk);
        runCascade(impl_->midR, mhR, midR + offset, chunk);

        runCascade(impl_->highL, mhL, highL + offset, chunk);
        runCascade(impl_->highR, mhR, highR + offset, chunk);
#endif
    }
}

void SGAutoMixIsolator3Band::processMixBlock(const float *inL, const float *inR,
                                             float *outL, float *outR,
                                             size_t frames,
                                             float lowGain, float midGain, float highGain) {
    if (frames == 0 || sampleRate_ <= 0.0 || impl_->scratchLowL.empty()) return;

    const size_t cap = impl_->scratchLowL.size();
    float *lL = impl_->scratchLowL.data();
    float *lR = impl_->scratchLowR.data();
    float *mL = impl_->scratchMidL.data();
    float *mR = impl_->scratchMidR.data();
    float *hL = impl_->scratchHighL.data();
    float *hR = impl_->scratchHighR.data();

    for (size_t offset = 0; offset < frames; offset += cap) {
        const size_t chunk = std::min(cap, frames - offset);
        processBlock(inL + offset, inR + offset, lL, lR, mL, mR, hL, hR, chunk);
        for (size_t i = 0; i < chunk; ++i) {
            outL[offset + i] = lowGain * lL[i] + midGain * mL[i] + highGain * hL[i];
            outR[offset + i] = lowGain * lR[i] + midGain * mR[i] + highGain * hR[i];
        }
    }
}

// MARK: - SGAutoMixBassSwapState

void SGAutoMixBassSwapState::configure(double sampleRate) {
    sampleRate_ = std::max(8000.0, sampleRate);
    reset();
}

void SGAutoMixBassSwapState::reset() {
    elapsedSamples_ = 0;
    active_ = false;
    complete_ = false;
}

void SGAutoMixBassSwapState::trigger(double durationSec) {
    const double clampedSec = std::min(kSGAutoMixBassSwapMaxSec,
                                       std::max(kSGAutoMixBassSwapMinSec, durationSec));
    totalSamples_ = std::max<size_t>(1, static_cast<size_t>(std::llround(clampedSec * sampleRate_)));
    elapsedSamples_ = 0;
    active_ = true;
    complete_ = false;
}

double SGAutoMixBassSwapState::progress() const {
    if (complete_) return 1.0;
    if (!active_ || totalSamples_ == 0) return 0.0;
    return std::min(1.0, static_cast<double>(elapsedSamples_) / static_cast<double>(totalSamples_));
}

void SGAutoMixBassSwapState::nextSampleGains(float *outGainA, float *outGainB) {
    if (!active_ && !complete_) {
        if (outGainA) *outGainA = 1.0f;
        if (outGainB) *outGainB = 0.0f;
        return;
    }
    if (complete_) {
        if (outGainA) *outGainA = 0.0f;
        if (outGainB) *outGainB = 1.0f;
        return;
    }

    const float p = static_cast<float>(elapsedSamples_) / static_cast<float>(totalSamples_);
    SGAutoMixComputeBassSwapGains(p, outGainA, outGainB);

    ++elapsedSamples_;
    if (elapsedSamples_ >= totalSamples_) {
        active_ = false;
        complete_ = true;
    }
}

// MARK: - SGAutoMixTimeStretcher

struct SGAutoMixTimeStretcher::Impl {
    signalsmith::stretch::SignalsmithStretch<float> stretch;
    std::vector<float> inL;
    std::vector<float> inR;
    std::vector<float> outL;
    std::vector<float> outR;
};

SGAutoMixTimeStretcher::SGAutoMixTimeStretcher()
    : impl_(std::make_unique<Impl>()) {}

SGAutoMixTimeStretcher::~SGAutoMixTimeStretcher() = default;

void SGAutoMixTimeStretcher::configure(double sampleRate, size_t maxBlockFrames) {
    sampleRate_ = std::max(8000.0, sampleRate);
    maxBlockFrames_ = std::max<size_t>(64, maxBlockFrames);

    const int blockSamples = std::max(64, static_cast<int>(std::llround(0.04 * sampleRate_)));
    const int intervalSamples = std::max(16, static_cast<int>(std::llround(0.01 * sampleRate_)));
    impl_->stretch.configure(2, blockSamples, intervalSamples);

    const size_t scratchCap = std::max<size_t>(maxBlockFrames_ * 4,
                                               static_cast<size_t>(blockSamples + intervalSamples) * 4);
    impl_->inL.assign(scratchCap, 0.0f);
    impl_->inR.assign(scratchCap, 0.0f);
    impl_->outL.assign(scratchCap, 0.0f);
    impl_->outR.assign(scratchCap, 0.0f);

    reset();
}

void SGAutoMixTimeStretcher::reset() {
    impl_->stretch.reset();
    inputFracAccum_ = 0.0;
    deckBFrame_ = 0.0;
    sourceReadCursor_ = 0;
}

int SGAutoMixTimeStretcher::inputLatency() const {
    return impl_->stretch.inputLatency();
}

int SGAutoMixTimeStretcher::outputLatency() const {
    return impl_->stretch.outputLatency();
}

int SGAutoMixTimeStretcher::advanceInputFrames(size_t outFrames, double rate) {
    inputFracAccum_ += static_cast<double>(outFrames) * rate;
    const int inFrames = static_cast<int>(std::floor(inputFracAccum_ + 0.5));
    inputFracAccum_ -= static_cast<double>(inFrames);
    return std::max(0, inFrames);
}

void SGAutoMixTimeStretcher::prime(SourceReadFn readFn, void *ctx, int64_t startFrame, double rate) {
    if (sampleRate_ <= 0.0) {
        configure(44100.0, 4096);
    }
    reset();
    deckBFrame_ = static_cast<double>(startFrame);

    const int inLat = impl_->stretch.inputLatency();
    const int seekLen = impl_->stretch.seekLength();
    const int outLat = impl_->stretch.outputLatency();
    const int64_t seekEnd = startFrame + static_cast<int64_t>(inLat);

    if (seekLen > 0) {
        const size_t padLen = static_cast<size_t>(seekLen);
        if (padLen > impl_->inL.size()) {
            impl_->inL.resize(padLen, 0.0f);
            impl_->inR.resize(padLen, 0.0f);
        }
        const int64_t seekStart = seekEnd - static_cast<int64_t>(seekLen);
        if (readFn) {
            readFn(ctx, seekStart, impl_->inL.data(), impl_->inR.data(), padLen);
        } else {
            std::fill_n(impl_->inL.data(), padLen, 0.0f);
            std::fill_n(impl_->inR.data(), padLen, 0.0f);
        }
        float *inPtrs[2] = { impl_->inL.data(), impl_->inR.data() };
        impl_->stretch.seek(inPtrs, seekLen, rate);
    }

    sourceReadCursor_ = seekEnd;

    int remainingDrop = outLat;
    while (remainingDrop > 0) {
        const size_t chunk = static_cast<size_t>(std::min<int>(remainingDrop, static_cast<int>(maxBlockFrames_)));
        if (chunk > impl_->outL.size()) {
            impl_->outL.resize(chunk, 0.0f);
            impl_->outR.resize(chunk, 0.0f);
        }
        const int inFrames = advanceInputFrames(chunk, rate);
        if (static_cast<size_t>(inFrames) > impl_->inL.size()) {
            impl_->inL.resize(static_cast<size_t>(inFrames), 0.0f);
            impl_->inR.resize(static_cast<size_t>(inFrames), 0.0f);
        }
        if (inFrames > 0) {
            if (readFn) {
                readFn(ctx, sourceReadCursor_, impl_->inL.data(), impl_->inR.data(), static_cast<size_t>(inFrames));
            } else {
                std::fill_n(impl_->inL.data(), static_cast<size_t>(inFrames), 0.0f);
                std::fill_n(impl_->inR.data(), static_cast<size_t>(inFrames), 0.0f);
            }
            sourceReadCursor_ += inFrames;
        }
        float *inPtrs[2] = { impl_->inL.data(), impl_->inR.data() };
        float *outPtrs[2] = { impl_->outL.data(), impl_->outR.data() };
        impl_->stretch.process(inPtrs, inFrames, outPtrs, static_cast<int>(chunk));
        remainingDrop -= static_cast<int>(chunk);
    }

    // Keep deckBFrame_ anchored at startFrame after latency compensation.
    deckBFrame_ = static_cast<double>(startFrame);
}

void SGAutoMixTimeStretcher::process(SourceReadFn readFn, void *ctx,
                                     float *outL, float *outR,
                                     size_t outFrames, double rate) {
    if (outFrames == 0 || sampleRate_ <= 0.0 || maxBlockFrames_ == 0) return;

    for (size_t offset = 0; offset < outFrames; offset += maxBlockFrames_) {
        const size_t chunk = std::min(maxBlockFrames_, outFrames - offset);
        const int inFrames = advanceInputFrames(chunk, rate);
        const size_t safeIn = std::min(static_cast<size_t>(inFrames), impl_->inL.size());

        if (safeIn > 0) {
            if (readFn) {
                readFn(ctx, sourceReadCursor_, impl_->inL.data(), impl_->inR.data(), safeIn);
            } else {
                std::fill_n(impl_->inL.data(), safeIn, 0.0f);
                std::fill_n(impl_->inR.data(), safeIn, 0.0f);
            }
            sourceReadCursor_ += static_cast<int64_t>(safeIn);
        }

        float *inPtrs[2] = { impl_->inL.data(), impl_->inR.data() };
        float *outPtrs[2] = { outL + offset, outR + offset };
        impl_->stretch.process(inPtrs, static_cast<int>(safeIn), outPtrs, static_cast<int>(chunk));

        deckBFrame_ += static_cast<double>(chunk) * rate;
    }
}

// MARK: - SGAutoMixDualDeckEngine

SGAutoMixDualDeckEngine::SGAutoMixDualDeckEngine() = default;
SGAutoMixDualDeckEngine::~SGAutoMixDualDeckEngine() = default;

void SGAutoMixDualDeckEngine::configure(double sampleRate, size_t maxBlockFrames) {
    maxBlockFrames_ = std::max<size_t>(64, maxBlockFrames);
    isolatorA_.configure(sampleRate, maxBlockFrames_);
    isolatorB_.configure(sampleRate, maxBlockFrames_);
    bassSwap_.configure(sampleRate);
    stretcherA_.configure(sampleRate, maxBlockFrames_);
    stretcherB_.configure(sampleRate, maxBlockFrames_);

    lowAL_.assign(maxBlockFrames_, 0.0f);
    lowAR_.assign(maxBlockFrames_, 0.0f);
    midAL_.assign(maxBlockFrames_, 0.0f);
    midAR_.assign(maxBlockFrames_, 0.0f);
    highAL_.assign(maxBlockFrames_, 0.0f);
    highAR_.assign(maxBlockFrames_, 0.0f);

    lowBL_.assign(maxBlockFrames_, 0.0f);
    lowBR_.assign(maxBlockFrames_, 0.0f);
    midBL_.assign(maxBlockFrames_, 0.0f);
    midBR_.assign(maxBlockFrames_, 0.0f);
    highBL_.assign(maxBlockFrames_, 0.0f);
    highBR_.assign(maxBlockFrames_, 0.0f);
}

void SGAutoMixDualDeckEngine::reset() {
    isolatorA_.reset();
    isolatorB_.reset();
    bassSwap_.reset();
    stretcherA_.reset();
    stretcherB_.reset();
}

void SGAutoMixDualDeckEngine::triggerBassSwap(double durationSec) {
    bassSwap_.trigger(durationSec);
}

void SGAutoMixDualDeckEngine::renderBlock(const float *deckAL, const float *deckAR,
                                          const float *deckBL, const float *deckBR,
                                          float *outL, float *outR,
                                          size_t frames,
                                          const SGAutoMixDeckGains &gains,
                                          bool enableSoftClip) {
    if (frames == 0 || maxBlockFrames_ == 0) return;

    const bool useBassSwap = bassSwap_.isActive() || bassSwap_.isComplete();
    for (size_t offset = 0; offset < frames; offset += maxBlockFrames_) {
        const size_t chunk = std::min(maxBlockFrames_, frames - offset);

        isolatorA_.processBlock(deckAL + offset, deckAR + offset,
                                lowAL_.data(), lowAR_.data(),
                                midAL_.data(), midAR_.data(),
                                highAL_.data(), highAR_.data(),
                                chunk);

        isolatorB_.processBlock(deckBL + offset, deckBR + offset,
                                lowBL_.data(), lowBR_.data(),
                                midBL_.data(), midBR_.data(),
                                highBL_.data(), highBR_.data(),
                                chunk);

        for (size_t i = 0; i < chunk; ++i) {
            float lowGainA = gains.lowA;
            float lowGainB = gains.lowB;
            if (useBassSwap) {
                bassSwap_.nextSampleGains(&lowGainA, &lowGainB);
            }
            const float sumL = lowGainA * lowAL_[i] + gains.midA * midAL_[i] + gains.highA * highAL_[i]
                             + lowGainB * lowBL_[i] + gains.midB * midBL_[i] + gains.highB * highBL_[i];
            const float sumR = lowGainA * lowAR_[i] + gains.midA * midAR_[i] + gains.highA * highAR_[i]
                             + lowGainB * lowBR_[i] + gains.midB * midBR_[i] + gains.highB * highBR_[i];
            outL[offset + i] = enableSoftClip ? SGAutoMixSoftClipSample(sumL) : sumL;
            outR[offset + i] = enableSoftClip ? SGAutoMixSoftClipSample(sumR) : sumR;
        }
    }
}

// MARK: - Objective-C Wrapper

#ifdef __OBJC__

@implementation SGAutoMixDualDeck {
    SGAutoMixDualDeckEngine _engine;
}

- (instancetype)initWithSampleRate:(double)sampleRate maxBlockFrames:(NSUInteger)maxBlockFrames {
    self = [super init];
    if (self) {
        _engine.configure(sampleRate, static_cast<size_t>(maxBlockFrames));
    }
    return self;
}

- (double)sampleRate {
    return _engine.isolatorA().sampleRate();
}

- (int)stretcherInputLatency {
    return _engine.stretcherB().inputLatency();
}

- (int)stretcherOutputLatency {
    return _engine.stretcherB().outputLatency();
}

- (double)deckBFrame {
    return _engine.stretcherB().deckBFrame();
}

- (BOOL)isBassSwapActive {
    return _engine.isBassSwapActive();
}

- (BOOL)isBassSwapComplete {
    return _engine.isBassSwapComplete();
}

- (void)configureWithSampleRate:(double)sampleRate maxBlockFrames:(NSUInteger)maxBlockFrames {
    _engine.configure(sampleRate, static_cast<size_t>(maxBlockFrames));
}

- (void)reset {
    _engine.reset();
}

- (void)triggerBassSwapWithDuration:(double)durationSec {
    _engine.triggerBassSwap(durationSec);
}

- (void)renderBlockWithDeckAL:(const float *)deckAL
                       deckAR:(const float *)deckAR
                       deckBL:(const float *)deckBL
                       deckBR:(const float *)deckBR
                         outL:(float *)outL
                         outR:(float *)outR
                       frames:(NSUInteger)frames
                        gains:(SGAutoMixDeckGains)gains
               enableSoftClip:(BOOL)enableSoftClip {
    _engine.renderBlock(deckAL, deckAR, deckBL, deckBR,
                        outL, outR, static_cast<size_t>(frames),
                        gains, enableSoftClip == YES);
}

@end

#endif /* __OBJC__ */
