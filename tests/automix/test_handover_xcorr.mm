#include "Shared/AutoMix/SGAutoMixHandover.h"

#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <vector>

static constexpr double kPi = 3.14159265358979323846;

static float pseudoRand(uint32_t &state) {
    state = state * 1664525u + 1013904223u;
    return static_cast<float>(static_cast<int32_t>(state)) / 2147483648.0f;
}

static void testSubBassLock(double sampleRate, size_t trueLag) {
    const size_t windowLen = static_cast<size_t>(std::llround(0.600 * sampleRate));
    const size_t templateLen = static_cast<size_t>(std::llround(0.100 * sampleRate));
    assert(trueLag + templateLen < windowLen);

    std::vector<float> music(windowLen, 0.0f);
    uint32_t rng = 0x12345678u;
    float lpNoise = 0.0f;
    for (size_t i = 0; i < windowLen; ++i) {
        const double t = static_cast<double>(i) / sampleRate;
        lpNoise = 0.7f * lpNoise + 0.3f * pseudoRand(rng);
        // Broadband music-like signal (multi-harmonic + FM + transients) + heavy 50 Hz sub-bass (+6 dB)
        const double env = 0.55 + 0.45 * std::sin(2.0 * kPi * 11.7 * t);
        const double harmonic = env * (0.24 * std::sin(2.0 * kPi * 330.0 * t + 1.5 * std::sin(2.0 * kPi * 19.0 * t))
                                     + 0.22 * std::sin(2.0 * kPi * 1170.0 * t + 1.1 * std::sin(2.0 * kPi * 37.0 * t))
                                     + 0.35 * lpNoise);
        const double subBass = 0.65 * std::sin(2.0 * kPi * 50.0 * t);
        music[i] = static_cast<float>(harmonic + subBass);
    }

    // Template from trueLag with -18 dB additive white noise + shifted 50 Hz sub-bass phase
    std::vector<float> tmpl(templateLen, 0.0f);
    uint32_t noiseRng = 0x9E3779B9u;
    for (size_t i = 0; i < templateLen; ++i) {
        const double t = static_cast<double>(i) / sampleRate;
        const float noise = 0.04f * pseudoRand(noiseRng);
        const float subOffset = 0.10f * static_cast<float>(std::sin(2.0 * kPi * 50.0 * t + 1.2));
        tmpl[i] = music[trueLag + i] + noise + subOffset;
    }

    const SGAutoMixHandoverMatch m = SGAutoMixMatchHandover(tmpl.data(), templateLen,
                                                            music.data(), windowLen,
                                                            sampleRate);
    std::printf("  Handover lock @ %.0f Hz: locked=%d lag=%d (true=%zu) ncc=%.4f sidelobe=%.2f fade=%.3fs\n",
                sampleRate, m.locked ? 1 : 0, m.bestLagSamples, trueLag, m.ncc, m.sidelobeRatio, m.fadeDurationSec);
    std::fflush(stdout);
    assert(m.locked);
    assert(std::abs(m.bestLagSamples - static_cast<int>(trueLag)) <= 1);
    assert(m.ncc >= kSGAutoMixHandoverMinNCC);
    assert(m.sidelobeRatio >= kSGAutoMixHandoverMinSidelobeRatio);
    assert(std::fabs(m.fadeDurationSec - kSGAutoMixHandoverMicroFadeSec) < 1e-6);
}

static void testUncorrelatedFallback() {
    const double sr = 48000.0;
    const size_t windowLen = 28800;
    const size_t templateLen = 4800;
    std::vector<float> win(windowLen), tmpl(templateLen);
    uint32_t rng1 = 0xCAFEBABEu, rng2 = 0xDEADBEEFu;
    for (size_t i = 0; i < windowLen; ++i) win[i] = 0.3f * pseudoRand(rng1);
    for (size_t i = 0; i < templateLen; ++i) tmpl[i] = 0.3f * pseudoRand(rng2);

    const SGAutoMixHandoverMatch m = SGAutoMixMatchHandover(tmpl.data(), templateLen, win.data(), windowLen, sr);
    assert(!m.locked);
    assert(m.ncc < kSGAutoMixHandoverMinNCC);
    assert(std::fabs(m.fadeDurationSec - kSGAutoMixHandoverFallbackFadeSec) < 1e-6);
    std::printf("  Uncorrelated fallback: PASSED (ncc=%.4f fade=%.3fs)\n", m.ncc, m.fadeDurationSec);
}

static void testSilentPadGate() {
    const double sr = 48000.0;
    const size_t windowLen = 28800;
    const size_t templateLen = 4800;
    std::vector<float> win(windowLen), tmpl(templateLen);
    for (size_t i = 0; i < windowLen; ++i) {
        win[i] = 0.001f * static_cast<float>(std::sin(2.0 * kPi * 440.0 * static_cast<double>(i) / sr)); // -60 dBFS
    }
    for (size_t i = 0; i < templateLen; ++i) {
        tmpl[i] = win[10000 + i];
    }

    const SGAutoMixHandoverMatch m = SGAutoMixMatchHandover(tmpl.data(), templateLen, win.data(), windowLen, sr);
    assert(!m.locked);
    assert(m.templateRMS < kSGAutoMixHandoverMinRMS);
    assert(std::fabs(m.fadeDurationSec - kSGAutoMixHandoverFallbackFadeSec) < 1e-6);
    std::printf("  Silent-pad RMS gate: PASSED (rms=%.6f fade=%.3fs)\n", m.templateRMS, m.fadeDurationSec);
}

static void testAtomicEpochAbort() {
    SGAutoMixAbortState abortState;
    const uint64_t ep = abortState.currentEpoch();
    abortState.beginBlend(ep, 48000.0);
    assert(abortState.abortFadeTotalSamples() == 720);

    bool shouldFlush = false;
    assert(!abortState.checkOrStartAbort(&shouldFlush));
    assert(!shouldFlush);
    assert(std::fabs(abortState.nextAbortMixFactor() - 1.0f) < 1e-6f);

    // Bump epoch mid-blend -> immediate 15 ms abort fade-back
    abortState.bumpEpoch();
    assert(abortState.checkOrStartAbort(&shouldFlush));
    assert(abortState.isAborting());
    assert(!shouldFlush);

    float prev = 1.01f;
    for (size_t i = 0; i < 720; ++i) {
        assert(abortState.checkOrStartAbort(&shouldFlush));
        assert(!shouldFlush);
        const float factor = abortState.nextAbortMixFactor();
        assert(factor <= prev + 1e-6f);
        assert(factor >= 0.0f && factor <= 1.0f);
        prev = factor;
    }
    assert(!abortState.checkOrStartAbort(&shouldFlush));
    assert(shouldFlush);
    assert(!abortState.isAborting());
    std::printf("  Atomic epoch 15 ms abort: PASSED (720 samples @ 48 kHz)\n");
}

int main() {
    std::printf("Running test_handover_xcorr...\n");
    testSubBassLock(48000.0, 12003);
    testSubBassLock(44100.0, 9877);
    testUncorrelatedFallback();
    testSilentPadGate();
    testAtomicEpochAbort();
    std::printf("test_handover_xcorr: ALL PASSED\n");
    return 0;
}
