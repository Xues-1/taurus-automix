#include "Shared/AutoMix/SGAutoMixDualDeck.h"

#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

static constexpr double kTestPi = 3.14159265358979323846;

static double computeRMS(const float *buf, size_t n) {
    double sumSq = 0.0;
    for (size_t i = 0; i < n; ++i) {
        const double v = static_cast<double>(buf[i]);
        sumSq += v * v;
    }
    return std::sqrt(sumSq / static_cast<double>(n));
}

static void testIsolatorFlatnessAtSampleRate(double sampleRate) {
    SGAutoMixIsolator3Band iso;
    const size_t block = 2048;
    iso.configure(sampleRate, block);

    const size_t warmupFrames = static_cast<size_t>(std::llround(0.6 * sampleRate));
    const size_t measFrames = static_cast<size_t>(std::llround(0.4 * sampleRate));
    const size_t totalFrames = warmupFrames + measFrames;

    std::vector<float> inL(totalFrames), inR(totalFrames);
    std::vector<float> outL(totalFrames), outR(totalFrames);

    double maxErrDb = 0.0;
    double worstFreq = 0.0;

    const int numFreqs = 45;
    for (int fi = 0; fi < numFreqs; ++fi) {
        const double t = static_cast<double>(fi) / static_cast<double>(numFreqs - 1);
        const double freq = 20.0 * std::pow(20000.0 / 20.0, t);
        if (freq >= 0.48 * sampleRate) continue;

        iso.reset();
        const double w = 2.0 * kTestPi * freq / sampleRate;
        for (size_t i = 0; i < totalFrames; ++i) {
            const float s = static_cast<float>(0.5 * std::sin(w * static_cast<double>(i)));
            inL[i] = s;
            inR[i] = s;
        }

        for (size_t pos = 0; pos < totalFrames; pos += block) {
            const size_t n = std::min(block, totalFrames - pos);
            iso.processMixBlock(inL.data() + pos, inR.data() + pos,
                                outL.data() + pos, outR.data() + pos,
                                n, 1.0f, 1.0f, 1.0f);
        }

        const double inRms = computeRMS(inL.data() + warmupFrames, measFrames);
        const double outRmsL = computeRMS(outL.data() + warmupFrames, measFrames);
        const double outRmsR = computeRMS(outR.data() + warmupFrames, measFrames);
        const double errDbL = std::fabs(20.0 * std::log10(outRmsL / inRms));
        const double errDbR = std::fabs(20.0 * std::log10(outRmsR / inRms));
        const double errDb = std::max(errDbL, errDbR);
        if (errDb > maxErrDb) {
            maxErrDb = errDb;
            worstFreq = freq;
        }
    }

    // Explicit crossover & edge checks: 20 Hz, 140 Hz, 3500 Hz, 20000 Hz
    const double edgeFreqs[] = {20.0, 140.0, 3500.0, 20000.0};
    for (double freq : edgeFreqs) {
        if (freq >= 0.48 * sampleRate) continue;
        iso.reset();
        const double w = 2.0 * kTestPi * freq / sampleRate;
        for (size_t i = 0; i < totalFrames; ++i) {
            const float s = static_cast<float>(0.5 * std::sin(w * static_cast<double>(i)));
            inL[i] = s;
            inR[i] = s;
        }
        for (size_t pos = 0; pos < totalFrames; pos += block) {
            const size_t n = std::min(block, totalFrames - pos);
            iso.processMixBlock(inL.data() + pos, inR.data() + pos,
                                outL.data() + pos, outR.data() + pos,
                                n, 1.0f, 1.0f, 1.0f);
        }
        const double inRms = computeRMS(inL.data() + warmupFrames, measFrames);
        const double outRms = computeRMS(outL.data() + warmupFrames, measFrames);
        const double errDb = std::fabs(20.0 * std::log10(outRms / inRms));
        if (errDb > maxErrDb) {
            maxErrDb = errDb;
            worstFreq = freq;
        }
    }

    std::printf("  Isolator flatness @ %.0f Hz: maxErr=%.5f dB (at %.1f Hz)\n",
                sampleRate, maxErrDb, worstFreq);
    assert(maxErrDb < 0.05);

    // Band separation checks at 60 Hz, 800 Hz, 10 kHz
    auto measureBands = [&](double freq, double &lowDb, double &midDb, double &highDb) {
        iso.reset();
        std::vector<float> lL(totalFrames), lR(totalFrames);
        std::vector<float> mL(totalFrames), mR(totalFrames);
        std::vector<float> hL(totalFrames), hR(totalFrames);
        const double w = 2.0 * kTestPi * freq / sampleRate;
        for (size_t i = 0; i < totalFrames; ++i) {
            const float s = static_cast<float>(0.5 * std::sin(w * static_cast<double>(i)));
            inL[i] = s;
            inR[i] = s;
        }
        for (size_t pos = 0; pos < totalFrames; pos += block) {
            const size_t n = std::min(block, totalFrames - pos);
            iso.processBlock(inL.data() + pos, inR.data() + pos,
                             lL.data() + pos, lR.data() + pos,
                             mL.data() + pos, mR.data() + pos,
                             hL.data() + pos, hR.data() + pos, n);
        }
        const double inRms = computeRMS(inL.data() + warmupFrames, measFrames);
        lowDb  = 20.0 * std::log10(std::max(1e-9, computeRMS(lL.data() + warmupFrames, measFrames) / inRms));
        midDb  = 20.0 * std::log10(std::max(1e-9, computeRMS(mL.data() + warmupFrames, measFrames) / inRms));
        highDb = 20.0 * std::log10(std::max(1e-9, computeRMS(hL.data() + warmupFrames, measFrames) / inRms));
    };

    double lDb, mDb, hDb;
    measureBands(60.0, lDb, mDb, hDb);
    assert(lDb > -0.5 && (lDb - mDb) > 20.0 && (lDb - hDb) > 40.0);

    measureBands(800.0, lDb, mDb, hDb);
    assert(mDb > -0.5 && (mDb - lDb) > 20.0 && (mDb - hDb) > 20.0);

    measureBands(10000.0, lDb, mDb, hDb);
    assert(hDb > -0.5 && (hDb - mDb) > 20.0 && (hDb - lDb) > 40.0);
}

static void testBassSwap() {
    float gA = 0.0f, gB = 0.0f;

    SGAutoMixComputeBassSwapGains(0.0f, &gA, &gB);
    assert(std::fabs(gA - 1.0f) < 1e-6f);
    assert(std::fabs(gB - 0.0f) < 1e-6f);

    SGAutoMixComputeBassSwapGains(1.0f, &gA, &gB);
    assert(std::fabs(gA - 0.0f) < 1e-6f);
    assert(std::fabs(gB - 1.0f) < 1e-6f);

    SGAutoMixComputeBassSwapGains(0.5f, &gA, &gB);
    const float expectedMidSum = std::pow(10.0f, -1.5f / 20.0f);
    assert(std::fabs(gA - gB) < 1e-6f);
    assert(std::fabs((gA + gB) - expectedMidSum) < 1e-4f);

    // Stateful clamping to [35 ms, 50 ms] at 48 kHz
    SGAutoMixBassSwapState state;
    state.configure(48000.0);
    state.trigger(0.010); // clamped to 35 ms -> 1680 samples
    size_t count = 0;
    while (state.isActive()) {
        state.nextSampleGains(&gA, &gB);
        ++count;
        assert(count <= 2000);
    }
    assert(count == 1680);
    assert(state.isComplete());

    state.trigger(0.120); // clamped to 50 ms -> 2400 samples
    count = 0;
    while (state.isActive()) {
        state.nextSampleGains(&gA, &gB);
        ++count;
        assert(count <= 3000);
    }
    assert(count == 2400);
    std::printf("  Bass swap tests: PASSED (midSum=%.5f, clamped 1680/2400 @ 48 kHz)\n", gA + gB);
}

static void testSoftClipper() {
    const float T = kSGAutoMixSoftClipThreshold;
    const float C = kSGAutoMixSoftClipCeiling;

    // Bit-exact passthrough below and at threshold
    const float linearVals[] = {0.0f, 0.1f, -0.5f, 0.75f, T, -T};
    for (float x : linearVals) {
        const float y = SGAutoMixSoftClipSample(x);
        assert(std::memcmp(&x, &y, sizeof(float)) == 0);
    }

    // C1 continuity across threshold
    const float eps = 1e-4f;
    const float yMinus = SGAutoMixSoftClipSample(T - eps);
    const float yAt    = SGAutoMixSoftClipSample(T);
    const float yPlus  = SGAutoMixSoftClipSample(T + eps);
    const float slopeL = (yAt - yMinus) / eps;
    const float slopeR = (yPlus - yAt) / eps;
    assert(std::fabs(slopeL - 1.0f) < 1e-3f);
    assert(std::fabs(slopeR - 1.0f) < 1e-2f);

    // Ceiling <= -0.3 dBFS and antisymmetry + monotonicity
    const float overdrives[] = {0.9f, 1.0f, 1.2f, 2.0f, 10.0f};
    float prev = T;
    for (float x : overdrives) {
        const float yPos = SGAutoMixSoftClipSample(x);
        const float yNeg = SGAutoMixSoftClipSample(-x);
        assert(std::fabs(yPos + yNeg) < 1e-6f);
        assert(yPos >= prev);
        assert(yPos <= C + 1e-6f);
        prev = yPos;
    }
    std::printf("  Soft-clipper tests: PASSED (T=%.6f, C=%.6f)\n", T, C);
}

struct BurstSource {
    std::vector<float> L;
    std::vector<float> R;
};

static void readBurstSource(void *ctx, int64_t startFrame, float *outL, float *outR, size_t frames) {
    const BurstSource *src = static_cast<const BurstSource *>(ctx);
    const int64_t total = static_cast<int64_t>(src->L.size());
    for (size_t i = 0; i < frames; ++i) {
        const int64_t idx = startFrame + static_cast<int64_t>(i);
        if (idx >= 0 && idx < total) {
            outL[i] = src->L[static_cast<size_t>(idx)];
            outR[i] = src->R[static_cast<size_t>(idx)];
        } else {
            outL[i] = 0.0f;
            outR[i] = 0.0f;
        }
    }
}

static void testSignalsmithStretch() {
    SGAutoMixTimeStretcher stretcher;
    stretcher.configure(44100.0, 2048);
    assert(stretcher.inputLatency() > 0);
    assert(stretcher.outputLatency() > 0);

    stretcher.configure(48000.0, 2048);
    assert(stretcher.inputLatency() > 0);
    assert(stretcher.outputLatency() > 0);

    // Fractional accumulator accuracy: <= 0.5 sample over 10,000 blocks
    const double rates[] = {128.0 / 123.0, 118.0 / 126.0, 1.0, 1.073};
    for (double rate : rates) {
        stretcher.reset();
        int64_t totalIn = 0;
        int64_t totalOut = 0;
        const size_t block = 512;
        for (int b = 0; b < 10000; ++b) {
            totalIn += stretcher.advanceInputFrames(block, rate);
            totalOut += static_cast<int64_t>(block);
            const double err = std::fabs(static_cast<double>(totalIn) - static_cast<double>(totalOut) * rate);
            assert(err <= 0.5 + 1e-9);
        }
    }

    // Latency compensation / burst alignment at startFrame = 4096
    const double sr = 48000.0;
    const int64_t startFrame = 4096;
    BurstSource src;
    src.L.assign(48000, 0.0f);
    src.R.assign(48000, 0.0f);
    for (size_t i = static_cast<size_t>(startFrame); i < static_cast<size_t>(startFrame + 1024); ++i) {
        const float s = static_cast<float>(0.6 * std::sin(2.0 * kTestPi * 440.0 * static_cast<double>(i) / sr));
        src.L[i] = s;
        src.R[i] = s;
    }

    for (double rate : {1.0, 1.08}) {
        stretcher.configure(sr, 1024);
        stretcher.prime(readBurstSource, &src, startFrame, rate);
        assert(std::fabs(stretcher.deckBFrame() - static_cast<double>(startFrame)) < 1e-6);

        std::vector<float> outL(1024), outR(1024);
        stretcher.process(readBurstSource, &src, outL.data(), outR.data(), 1024, rate);
        const double firstBlockRms = computeRMS(outL.data(), 1024);
        assert(firstBlockRms > 0.15);
        assert(std::fabs(stretcher.deckBFrame() - (static_cast<double>(startFrame) + 1024.0 * rate)) < 1e-6);
    }

    // Impulse-alignment test: impulse at startFrame=4096 must emerge at output index 0 (±2 samples)
    {
        BurstSource impSrc;
        impSrc.L.assign(16384, 0.0f);
        impSrc.R.assign(16384, 0.0f);
        impSrc.L[static_cast<size_t>(startFrame)] = 1.0f;
        impSrc.R[static_cast<size_t>(startFrame)] = 1.0f;

        stretcher.configure(sr, 2048);
        stretcher.prime(readBurstSource, &impSrc, startFrame, 1.0);
        std::vector<float> impOutL(2048, 0.0f), impOutR(2048, 0.0f);
        stretcher.process(readBurstSource, &impSrc, impOutL.data(), impOutR.data(), 2048, 1.0);

        size_t peakIdx = 0;
        float peakVal = 0.0f;
        for (size_t i = 0; i < 2048; ++i) {
            const float a = std::fabs(impOutL[i]);
            if (a > peakVal) {
                peakVal = a;
                peakIdx = i;
            }
        }
        std::printf("  Impulse alignment: peakIdx=%zu peakVal=%.4f\n", peakIdx, peakVal);
        assert(peakIdx <= 2);
        assert(peakVal > 0.5f);
    }

    std::printf("  Signalsmith Stretch tests: PASSED (inLat=%d, outLat=%d @ 48 kHz)\n",
                stretcher.inputLatency(), stretcher.outputLatency());
}

static void testDualDeckMix() {
    SGAutoMixDualDeckEngine engine;
    const double sr = 48000.0;
    const size_t frames = 512;
    engine.configure(sr, frames);
    engine.triggerBassSwap(0.040);

    std::vector<float> aL(frames), aR(frames), bL(frames), bR(frames), outL(frames), outR(frames);
    for (size_t i = 0; i < frames; ++i) {
        const float sA = static_cast<float>(0.8 * std::sin(2.0 * kTestPi * 60.0 * static_cast<double>(i) / sr));
        const float sB = static_cast<float>(0.8 * std::sin(2.0 * kTestPi * 75.0 * static_cast<double>(i) / sr));
        aL[i] = aR[i] = sA;
        bL[i] = bR[i] = sB;
    }

    SGAutoMixDeckGains gains{1.0f, 1.0f, 1.0f, 0.0f, 1.0f, 1.0f};
    for (int b = 0; b < 6; ++b) {
        engine.renderBlock(aL.data(), aR.data(), bL.data(), bR.data(),
                           outL.data(), outR.data(), frames, gains, true);
        for (size_t i = 0; i < frames; ++i) {
            assert(std::fabs(outL[i]) <= kSGAutoMixSoftClipCeiling + 1e-6f);
            assert(std::fabs(outR[i]) <= kSGAutoMixSoftClipCeiling + 1e-6f);
        }
    }
    assert(engine.isBassSwapComplete());

    // Chunked renderBlock test (frames=1024 > maxBlockFrames=256) + stretcherA configured
    SGAutoMixDualDeckEngine chunkEngine;
    chunkEngine.configure(sr, 256);
    assert(chunkEngine.stretcherA().inputLatency() > 0);
    assert(chunkEngine.stretcherB().inputLatency() > 0);
    std::vector<float> caL(1024, 0.25f), caR(1024, 0.25f), cbL(1024, 0.25f), cbR(1024, 0.25f);
    std::vector<float> coL(1024, 0.0f), coR(1024, 0.0f);
    SGAutoMixDeckGains unity{1.0f, 1.0f, 1.0f, 1.0f, 1.0f, 1.0f};
    chunkEngine.renderBlock(caL.data(), caR.data(), cbL.data(), cbR.data(), coL.data(), coR.data(), 1024, unity, true);
    for (size_t i = 0; i < 1024; ++i) {
        assert(std::fabs(coL[i]) <= kSGAutoMixSoftClipCeiling + 1e-6f);
    }

    std::printf("  Dual-deck end-to-end mix: PASSED\n");
}

int main() {
    std::printf("Running test_dual_deck...\n");
    testIsolatorFlatnessAtSampleRate(44100.0);
    testIsolatorFlatnessAtSampleRate(48000.0);
    testBassSwap();
    testSoftClipper();
    testSignalsmithStretch();
    testDualDeckMix();
    std::printf("test_dual_deck: ALL PASSED\n");
    return 0;
}
