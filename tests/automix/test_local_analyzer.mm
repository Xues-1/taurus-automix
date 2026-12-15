#include "Shared/AutoMix/SGAutoMixLocalAnalyzer.h"

#include <cassert>
#include <cmath>
#include <cstdio>
#include <cstdint>
#include <vector>

namespace {

constexpr double kSampleRate = SG_AUTOMIX_LOCAL_SAMPLE_RATE;
constexpr double kPi = 3.14159265358979323846;

uint32_t nextRand(uint32_t &state) {
    state = state * 1664525u + 1013904223u;
    return state;
}

float randUniform(uint32_t &state) {
    return static_cast<float>(nextRand(state) >> 8) / 16777216.0f * 2.0f - 1.0f;
}

// Synthesizes a percussive beat track (kick + hi-hat) at `bpm` with optional phase offset.
std::vector<float> synthPercussiveWindow(double startSec, double durSec, double bpm, double firstBeatOffsetSec) {
    size_t n = static_cast<size_t>(std::llround(durSec * kSampleRate));
    std::vector<float> buf(n, 0.0f);
    double beatPeriod = 60.0 / bpm;
    uint32_t rng = 0x12345678u;

    for (size_t i = 0; i < n; ++i) {
        double t = startSec + static_cast<double>(i) / kSampleRate;
        double rel = t - firstBeatOffsetSec;
        double beatPos = (rel >= 0.0) ? std::fmod(rel, beatPeriod) : (beatPeriod + std::fmod(rel, beatPeriod));
        if (beatPos >= beatPeriod) beatPos -= beatPeriod;

        // Kick drum on every beat
        float kick = 0.0f;
        if (beatPos < 0.09) {
            double env = std::exp(-beatPos / 0.025);
            double freq = 55.0 + 110.0 * std::exp(-beatPos / 0.015);
            kick = static_cast<float>(0.65 * env * std::sin(2.0 * kPi * freq * beatPos));
        }

        // Sub-bass continuous pulse
        float sub = static_cast<float>(0.12 * std::sin(2.0 * kPi * 55.0 * t));

        // Hi-hat on off-beats (broadband noise > 4 kHz approximated with high-passed noise)
        double halfPos = std::fmod(beatPos + 0.5 * beatPeriod, beatPeriod);
        float hat = 0.0f;
        float r0 = randUniform(rng);
        static float prevR = 0.0f;
        float hp = r0 - prevR;
        prevR = r0;
        if (halfPos < 0.03) {
            hat = static_cast<float>(0.18 * std::exp(-halfPos / 0.008) * hp);
        }

        buf[i] = kick + sub + hat;
    }
    return buf;
}

// Adds a synthetic vocal (harmonic F0=220 Hz + 5.5 Hz +-3% vibrato + formants in 600-2500 Hz)
void addSyntheticVocal(std::vector<float> &buf, double winStartSec, double vocStartSec, double vocEndSec) {
    double phase = 0.0;
    for (size_t i = 0; i < buf.size(); ++i) {
        double t = winStartSec + static_cast<double>(i) / kSampleRate;
        if (t < vocStartSec || t > vocEndSec) continue;

        double vib = 1.0 + 0.03 * std::sin(2.0 * kPi * 5.5 * t);
        double f0 = 220.0 * vib;
        phase += 2.0 * kPi * f0 / kSampleRate;

        // Harmonic stack weighted in 600-2500 Hz formant region (harmonics 3..11)
        double s = 0.0;
        for (int h = 3; h <= 11; ++h) {
            double fh = f0 * h;
            double formant1 = std::exp(-0.5 * std::pow((fh - 800.0) / 220.0, 2.0));
            double formant2 = 0.8 * std::exp(-0.5 * std::pow((fh - 1700.0) / 320.0, 2.0));
            double amp = 0.22 * (formant1 + formant2);
            s += amp * std::sin(phase * h);
        }
        // Gentle syllabic amplitude modulation at ~5 Hz
        double ampMod = 0.85 + 0.15 * std::sin(2.0 * kPi * 5.5 * t);
        buf[i] += static_cast<float>(s * ampMod);
    }
}

void testTempoAndBeatgrid(double targetBPM) {
    const double totalDur = 180.0;
    const double phaseOffset = 0.12;
    auto w0 = synthPercussiveWindow(0.0, 45.0, targetBPM, phaseOffset);
    auto w1 = synthPercussiveWindow(62.0, 5.0, targetBPM, phaseOffset);
    auto w2 = synthPercussiveWindow(87.5, 5.0, targetBPM, phaseOffset);
    auto w3 = synthPercussiveWindow(113.0, 5.0, targetBPM, phaseOffset);
    auto w4 = synthPercussiveWindow(135.0, 45.0, targetBPM, phaseOffset);

    SGAutoMixPCMWindow windows[5] = {
        {w0.data(), w0.size(), 0.0},
        {w1.data(), w1.size(), 62.0},
        {w2.data(), w2.size(), 87.5},
        {w3.data(), w3.size(), 113.0},
        {w4.data(), w4.size(), 135.0},
    };

    SGAutoMixLocalAnalysis res;
    bool ok = SGAutoMixAnalyzePCMWindows(windows, 5, totalDur, kSampleRate, 0.0, &res);
    assert(ok);
    assert(res.valid);

    std::printf("  [Tempo %.1f BPM] est=%.2f conf=%.2f time=%.2f ms beats(in=%zu, out=%zu)\n",
                targetBPM, res.bpm, res.bpmConfidence, res.analysisDurationMs,
                res.introBeatCount, res.outroBeatCount);
    std::fflush(stdout);

    assert(std::fabs(res.bpm - targetBPM) < 0.75);
    assert(res.bpmConfidence > 0.4);
    assert(res.analysisDurationMs < 80.0);
    assert(res.introBeatCount > 20);
    assert(res.outroBeatCount > 20);

    // Check beat phase error against nearest true beat
    double beatPeriod = 60.0 / targetBPM;
    double firstEst = res.introBeats[0];
    double kNearest = std::round((firstEst - phaseOffset) / beatPeriod);
    double trueBeat = phaseOffset + kNearest * beatPeriod;
    double phaseErrMs = std::fabs(firstEst - trueBeat) * 1000.0;
    std::printf("    firstBeat=%.4fs trueBeat=%.4fs phaseErr=%.2f ms\n", firstEst, trueBeat, phaseErrMs);
    std::fflush(stdout);
    assert(phaseErrMs < 25.0);
}

void testOctaveFolding() {
    // 144 BPM track with reference 72 -> ~72 BPM
    auto w0 = synthPercussiveWindow(0.0, 45.0, 144.0, 0.0);
    auto w4 = synthPercussiveWindow(135.0, 45.0, 144.0, 0.0);
    SGAutoMixPCMWindow wins[2] = {
        {w0.data(), w0.size(), 0.0},
        {w4.data(), w4.size(), 135.0},
    };
    SGAutoMixLocalAnalysis res;
    assert(SGAutoMixAnalyzePCMWindows(wins, 2, 180.0, kSampleRate, 72.0, &res));
    std::printf("  [Fold 144->ref 72] est=%.2f\n", res.bpm);
    assert(std::fabs(res.bpm - 72.0) < 1.0);

    // 72 BPM track with reference 144 -> ~144 BPM
    auto w0b = synthPercussiveWindow(0.0, 45.0, 72.0, 0.0);
    auto w4b = synthPercussiveWindow(135.0, 45.0, 72.0, 0.0);
    SGAutoMixPCMWindow winsB[2] = {
        {w0b.data(), w0b.size(), 0.0},
        {w4b.data(), w4b.size(), 135.0},
    };
    assert(SGAutoMixAnalyzePCMWindows(winsB, 2, 180.0, kSampleRate, 144.0, &res));
    std::printf("  [Fold 72->ref 144] est=%.2f\n", res.bpm);
    assert(std::fabs(res.bpm - 144.0) < 1.5);
}

void testInstrumentalVsVocal() {
    // 1. Instrumental only
    auto instIn = synthPercussiveWindow(0.0, 45.0, 124.0, 0.0);
    auto instOut = synthPercussiveWindow(135.0, 45.0, 124.0, 0.0);
    SGAutoMixPCMWindow instWins[2] = {
        {instIn.data(), instIn.size(), 0.0},
        {instOut.data(), instOut.size(), 135.0},
    };
    SGAutoMixLocalAnalysis instRes;
    assert(SGAutoMixAnalyzePCMWindows(instWins, 2, 180.0, kSampleRate, 0.0, &instRes));
    std::printf("  [Instrumental] introVocal=%.3f outroVocal=%.3f\n",
                instRes.introVocalRatio, instRes.outroVocalRatio);
    assert(instRes.introVocalRatio < 0.20);
    assert(instRes.outroVocalRatio < 0.20);

    // 2. Vocal track: vocals from 12s to 35s in intro
    auto vocIn = synthPercussiveWindow(0.0, 45.0, 124.0, 0.0);
    addSyntheticVocal(vocIn, 0.0, 12.0, 35.0);
    auto vocOut = synthPercussiveWindow(135.0, 45.0, 124.0, 0.0);
    SGAutoMixPCMWindow vocWins[2] = {
        {vocIn.data(), vocIn.size(), 0.0},
        {vocOut.data(), vocOut.size(), 135.0},
    };
    SGAutoMixLocalAnalysis vocRes;
    assert(SGAutoMixAnalyzePCMWindows(vocWins, 2, 180.0, kSampleRate, 0.0, &vocRes));
    std::printf("  [Vocal] introVocal=%.3f vocStart=%.2fs mixIn=%.2fs\n",
                vocRes.introVocalRatio, vocRes.introVocalStartSeconds, vocRes.recommendedMixInSeconds);
    assert(vocRes.introVocalRatio > 0.35);
    assert(vocRes.introVocalStartSeconds >= 8.0 && vocRes.introVocalStartSeconds <= 16.0);
    assert(vocRes.recommendedMixInSeconds < vocRes.introVocalStartSeconds);
}

void testBS1770GatedLUFS() {
    const size_t n = static_cast<size_t>(10.0 * kSampleRate);
    std::vector<float> sine(n, 0.0f);
    for (size_t i = 0; i < n; ++i) {
        double t = static_cast<double>(i) / kSampleRate;
        sine[i] = static_cast<float>(0.5 * std::sin(2.0 * kPi * 1000.0 * t));
    }

    SGAutoMixPCMWindow win1[1] = {{sine.data(), sine.size(), 0.0}};
    SGAutoMixLocalAnalysis res1;
    assert(SGAutoMixAnalyzePCMWindows(win1, 1, 10.0, kSampleRate, 0.0, &res1));
    std::printf("  [LUFS 1kHz@0.5] integratedLUFS=%.3f (expected ~ -9.031)\n", res1.integratedLUFS);
    assert(std::fabs(res1.integratedLUFS - (-9.031)) < 0.35);

    // 50% silence + 50% 1 kHz sine @ 0.5 -> gating should keep LUFS near -9.03
    std::vector<float> gated(n, 0.0f);
    for (size_t i = n / 2; i < n; ++i) {
        gated[i] = sine[i];
    }
    SGAutoMixPCMWindow win2[1] = {{gated.data(), gated.size(), 0.0}};
    SGAutoMixLocalAnalysis res2;
    assert(SGAutoMixAnalyzePCMWindows(win2, 1, 10.0, kSampleRate, 0.0, &res2));
    std::printf("  [LUFS 50%% silence] integratedLUFS=%.3f (expected ~ -9.031)\n", res2.integratedLUFS);
    assert(std::fabs(res2.integratedLUFS - (-9.031)) < 0.45);

    // Pure silence -> NAN
    std::vector<float> silence(n, 0.0f);
    SGAutoMixPCMWindow win3[1] = {{silence.data(), silence.size(), 0.0}};
    SGAutoMixLocalAnalysis res3;
    assert(SGAutoMixAnalyzePCMWindows(win3, 1, 10.0, kSampleRate, 0.0, &res3));
    std::printf("  [LUFS silence] isnan=%d\n", std::isnan(res3.integratedLUFS) ? 1 : 0);
    assert(std::isnan(res3.integratedLUFS));
}

void testEdgeCases() {
    SGAutoMixLocalAnalysis res;
    assert(!SGAutoMixAnalyzePCMWindows(nullptr, 0, 0.0, kSampleRate, 0.0, &res));

    SGAutoMixPCMWindow emptyWin[1] = {{nullptr, 0, 0.0}};
    assert(!SGAutoMixAnalyzePCMWindows(emptyWin, 1, 10.0, kSampleRate, 0.0, &res));

    // Short 10s track
    auto shortWin = synthPercussiveWindow(0.0, 10.0, 120.0, 0.0);
    SGAutoMixPCMWindow win[1] = {{shortWin.data(), shortWin.size(), 0.0}};
    assert(SGAutoMixAnalyzePCMWindows(win, 1, 10.0, kSampleRate, 0.0, &res));
    assert(res.valid);
    assert(res.durationSeconds == 10.0);
}

} // namespace

int main() {
    std::printf("Running test_local_analyzer...\n");
    testTempoAndBeatgrid(120.0);
    testTempoAndBeatgrid(128.0);
    testOctaveFolding();
    testInstrumentalVsVocal();
    testBS1770GatedLUFS();
    testEdgeCases();
    std::printf("test_local_analyzer: ALL PASSED\n");
    return 0;
}
