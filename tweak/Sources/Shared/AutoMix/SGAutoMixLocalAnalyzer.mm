#ifdef __OBJC__
#import "SGAutoMixLocalAnalyzer.h"
#else
#include "SGAutoMixLocalAnalyzer.h"
#endif

#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstring>
#include <vector>

#if defined(__APPLE__)
#import <Accelerate/Accelerate.h>
#import <AudioToolbox/ExtendedAudioFile.h>
#endif

namespace {

constexpr size_t kFFTSize = 512;
constexpr size_t kHopSize = 256;
constexpr size_t kHalfFFT = kFFTSize / 2;
constexpr double kPi = 3.14159265358979323846;

inline double clampDouble(double v, double lo, double hi) {
    return std::max(lo, std::min(hi, v));
}

inline float clampFloat(float v, float lo, float hi) {
    return std::max(lo, std::min(hi, v));
}

inline float fastLog2(float x) {
    uint32_t bits = 0;
    std::memcpy(&bits, &x, sizeof(bits));
    return static_cast<float>(bits) * 1.1920928955078125e-7f - 126.94269504f;
}

struct BiquadDouble {
    double b0 = 1.0, b1 = 0.0, b2 = 0.0;
    double a1 = 0.0, a2 = 0.0;
    double z1 = 0.0, z2 = 0.0;

    void reset() {
        z1 = 0.0;
        z2 = 0.0;
    }

    inline double process(double x) {
        double y = b0 * x + z1;
        z1 = b1 * x - a1 * y + z2;
        z2 = b2 * x - a2 * y;
        return y;
    }
};

void configureBS1770KWeighting(double sampleRate, BiquadDouble &stage1, BiquadDouble &stage2) {
    // Stage 1: ITU-R BS.1770-4 high-shelf pre-filter
    {
        const double db = 3.999843853973347;
        const double f0 = 1681.974450955533;
        const double Q = 0.7071752369554196;
        const double K = std::tan(kPi * f0 / sampleRate);
        const double Vh = std::pow(10.0, db / 20.0);
        const double Vb = std::pow(Vh, 0.4996667741545416);
        const double a0 = 1.0 + K / Q + K * K;
        stage1.b0 = (Vh + Vb * K / Q + K * K) / a0;
        stage1.b1 = 2.0 * (K * K - Vh) / a0;
        stage1.b2 = (Vh - Vb * K / Q + K * K) / a0;
        stage1.a1 = 2.0 * (K * K - 1.0) / a0;
        stage1.a2 = (1.0 - K / Q + K * K) / a0;
        stage1.reset();
    }

    // Stage 2: ITU-R BS.1770-4 RLB high-pass filter
    {
        const double f0 = 38.13547087602444;
        const double Q = 0.5003270373238773;
        const double K = std::tan(kPi * f0 / sampleRate);
        const double a0 = 1.0 + K / Q + K * K;
        stage2.b0 = 1.0 / a0;
        stage2.b1 = -2.0 / a0;
        stage2.b2 = 1.0 / a0;
        stage2.a1 = 2.0 * (K * K - 1.0) / a0;
        stage2.a2 = (1.0 - K / Q + K * K) / a0;
        stage2.reset();
    }
}

struct STFTProcessor {
    float hann[kFFTSize];
    float windowed[kFFTSize];
    float mags[kHalfFFT];

#if defined(__APPLE__)
    FFTSetup fftSetup = nullptr;
    float realBuf[kHalfFFT];
    float imagBuf[kHalfFFT];
    DSPSplitComplex splitComplex;
#else
    static constexpr size_t kRealHalf = kFFTSize / 2;
    float fftRe[kRealHalf];
    float fftIm[kRealHalf];
    uint16_t bitRev[kRealHalf];
    float twiddleRe[kRealHalf / 2];
    float twiddleIm[kRealHalf / 2];
    float unpackCos[kRealHalf / 2];
    float unpackSin[kRealHalf / 2];
#endif

    STFTProcessor() {
        for (size_t i = 0; i < kFFTSize; ++i) {
            hann[i] = 0.5f * (1.0f - std::cos(2.0f * static_cast<float>(kPi) * static_cast<float>(i) /
                                              static_cast<float>(kFFTSize)));
        }
#if defined(__APPLE__)
        fftSetup = vDSP_create_fftsetup(9, kFFTRadix2);
        splitComplex.realp = realBuf;
        splitComplex.imagp = imagBuf;
#else
        for (size_t i = 0; i < kRealHalf; ++i) {
            size_t x = i;
            size_t rev = 0;
            for (int b = 0; b < 8; ++b) {
                rev = (rev << 1) | (x & 1u);
                x >>= 1;
            }
            bitRev[i] = static_cast<uint16_t>(rev);
        }
        for (size_t k = 0; k < kRealHalf / 2; ++k) {
            double angle = -2.0 * kPi * static_cast<double>(k) / static_cast<double>(kRealHalf);
            twiddleRe[k] = static_cast<float>(std::cos(angle));
            twiddleIm[k] = static_cast<float>(std::sin(angle));
        }
        for (size_t k = 0; k < kRealHalf / 2; ++k) {
            double angle = -2.0 * kPi * static_cast<double>(k) / static_cast<double>(kFFTSize);
            unpackCos[k] = static_cast<float>(std::cos(angle));
            unpackSin[k] = static_cast<float>(std::sin(angle));
        }
#endif
    }

    ~STFTProcessor() {
#if defined(__APPLE__)
        if (fftSetup) {
            vDSP_destroy_fftsetup(fftSetup);
            fftSetup = nullptr;
        }
#endif
    }

    // Computes power spectrum |X[k]|^2 for k = 0 .. kHalfFFT - 1.
    void computePowerSpectrum(const float *frame) {
#if defined(__APPLE__)
        vDSP_vmul(frame, 1, hann, 1, windowed, 1, kFFTSize);
        vDSP_ctoz(reinterpret_cast<const DSPComplex *>(windowed), 2, &splitComplex, 1, kHalfFFT);
        vDSP_fft_zrip(fftSetup, &splitComplex, 1, 9, kFFTDirection_Forward);
        // vDSP_fft_zrip packs Nyquist (X[N/2]) into imagp[0]; zero it so bin 0 is pure DC power.
        splitComplex.imagp[0] = 0.0f;
        vDSP_zvmags(&splitComplex, 1, mags, 1, kHalfFFT);
        // vDSP_fft_zrip scales by 2x (power by 4x). Scale by 0.25 to match unnormalized DFT |X[k]|^2.
        const float scale = 0.25f;
        vDSP_vsmul(mags, 1, &scale, mags, 1, kHalfFFT);
        mags[0] = splitComplex.realp[0] * splitComplex.realp[0] * 0.25f;
#else
        // 256-point complex FFT on packed real input: z[n] = x[2n] + i*x[2n+1]
        for (size_t i = 0; i < kRealHalf; ++i) {
            size_t j = bitRev[i];
            fftRe[j] = frame[2 * i] * hann[2 * i];
            fftIm[j] = frame[2 * i + 1] * hann[2 * i + 1];
        }
        for (size_t len = 2; len <= kRealHalf; len <<= 1) {
            size_t half = len >> 1;
            size_t step = kRealHalf / len;
            for (size_t i = 0; i < kRealHalf; i += len) {
                for (size_t j = 0; j < half; ++j) {
                    float wr = twiddleRe[j * step];
                    float wi = twiddleIm[j * step];
                    float tr = wr * fftRe[i + j + half] - wi * fftIm[i + j + half];
                    float ti = wr * fftIm[i + j + half] + wi * fftRe[i + j + half];
                    float ur = fftRe[i + j];
                    float ui = fftIm[i + j];
                    fftRe[i + j] = ur + tr;
                    fftIm[i + j] = ui + ti;
                    fftRe[i + j + half] = ur - tr;
                    fftIm[i + j + half] = ui - ti;
                }
            }
        }
        // Unpack bins 0 .. kRealHalf-1
        mags[0] = (fftRe[0] + fftIm[0]) * (fftRe[0] + fftIm[0]);
        mags[kRealHalf / 2] = fftRe[kRealHalf / 2] * fftRe[kRealHalf / 2] +
                              fftIm[kRealHalf / 2] * fftIm[kRealHalf / 2];
        for (size_t k = 1; k < kRealHalf / 2; ++k) {
            size_t nk = kRealHalf - k;
            float zkr = fftRe[k], zki = fftIm[k];
            float znr = fftRe[nk], zni = fftIm[nk];
            float er = 0.5f * (zkr + znr);
            float ei = 0.5f * (zki - zni);
            float orr = 0.5f * (zki + zni);
            float oi = -0.5f * (zkr - znr);
            float wr = unpackCos[k], wi = unpackSin[k];
            float tr = wr * orr - wi * oi;
            float ti = wr * oi + wi * orr;
            float xr = er + tr, xi = ei + ti;
            float xnr = er - tr, xni = -(ei - ti);
            mags[k] = xr * xr + xi * xi;
            mags[nk] = xnr * xnr + xni * xni;
        }
#endif
    }
};

struct WindowFeatures {
    double startSeconds = 0.0;
    double durationSeconds = 0.0;
    double rmsDBFS = -120.0;
    std::vector<float> onset;
    std::vector<float> frameScore;
};

double goertzelMagnitudeWithCoeff(const float *x, size_t n, double coeff) {
    if (n == 0) return 0.0;
    double q0 = 0.0, q1 = 0.0, q2 = 0.0;
    for (size_t i = 0; i < n; ++i) {
        q0 = coeff * q1 - q2 + static_cast<double>(x[i]);
        q2 = q1;
        q1 = q0;
    }
    double power = q1 * q1 + q2 * q2 - q1 * q2 * coeff;
    return power > 0.0 ? std::sqrt(power) : 0.0;
}

size_t extractBeatsForWindow(const WindowFeatures &wf,
                             double beatPeriodSeconds,
                             double fps,
                             double *outBeats,
                             size_t maxBeats) {
    if (wf.onset.empty() || beatPeriodSeconds <= 0.0 || maxBeats == 0) return 0;

    const double periodFrames = beatPeriodSeconds * fps;
    if (periodFrames < 2.0) return 0;

    const size_t numFrames = wf.onset.size();
    double bestPhi = 0.0;
    double bestScore = -1.0;

    for (double phi = 0.0; phi < periodFrames; phi += 0.25) {
        double score = 0.0;
        for (double f = phi; f < static_cast<double>(numFrames); f += periodFrames) {
            size_t idx0 = static_cast<size_t>(f);
            double frac = f - static_cast<double>(idx0);
            float v0 = wf.onset[idx0];
            float v1 = (idx0 + 1 < numFrames) ? wf.onset[idx0 + 1] : v0;
            score += static_cast<double>(v0 + frac * (v1 - v0));
        }
        if (score > bestScore) {
            bestScore = score;
            bestPhi = phi;
        }
    }

    size_t count = 0;
    for (double f = bestPhi; f < static_cast<double>(numFrames) && count < maxBeats; f += periodFrames) {
        // Frame center corresponds to (f * kHopSize + kFFTSize * 0.5) / sampleRate,
        // or frame start f / fps; onset peaks align closely with frame start f / fps.
        double t = wf.startSeconds + f / fps;
        outBeats[count++] = t;
    }
    return count;
}

} // namespace

extern "C" double SGAutoMixFoldBPMToReference(double estimatedBPM,
                                              double referenceBPM,
                                              double *outFoldMultiplier,
                                              double *outDelta) {
    if (!std::isfinite(estimatedBPM) || estimatedBPM <= 0.0) {
        if (outFoldMultiplier) *outFoldMultiplier = 1.0;
        if (outDelta) *outDelta = NAN;
        return estimatedBPM;
    }

    // First fold estimatedBPM into [55, 190] if outside.
    double baseBPM = estimatedBPM;
    while (baseBPM > 0.0 && baseBPM < 55.0) baseBPM *= 2.0;
    while (baseBPM > 190.0) baseBPM *= 0.5;

    if (!std::isfinite(referenceBPM) || referenceBPM <= 0.0) {
        if (outFoldMultiplier) *outFoldMultiplier = baseBPM / estimatedBPM;
        if (outDelta) *outDelta = NAN;
        return baseBPM;
    }

    static constexpr double kFactors[3] = {0.5, 1.0, 2.0};
    double bestFactor = 1.0;
    double bestDelta = INFINITY;
    bool foundInRange = false;

    for (double factor : kFactors) {
        double folded = baseBPM * factor;
        if (folded < 55.0 || folded > 190.0) continue;
        double denom = std::max(referenceBPM, folded);
        double delta = denom > 0.0 ? std::fabs(referenceBPM - folded) / denom : INFINITY;
        if (!foundInRange || delta < bestDelta) {
            foundInRange = true;
            bestDelta = delta;
            bestFactor = factor;
        }
    }

    double result = baseBPM * bestFactor;
    double denom = std::max(referenceBPM, result);
    double delta = denom > 0.0 ? std::fabs(referenceBPM - result) / denom : NAN;
    if (outFoldMultiplier) *outFoldMultiplier = result / estimatedBPM;
    if (outDelta) *outDelta = delta;
    return result;
}

extern "C" bool SGAutoMixAnalyzePCMWindows(const SGAutoMixPCMWindow *windows,
                                           size_t windowCount,
                                           double totalDurationSeconds,
                                           double sampleRate,
                                           double referenceBPM,
                                           SGAutoMixLocalAnalysis *outAnalysis) {
    if (!outAnalysis) return false;
    std::memset(outAnalysis, 0, sizeof(*outAnalysis));
    outAnalysis->integratedLUFS = NAN;
    outAnalysis->truePeakDBFS = -120.0;
    outAnalysis->introRMSdBFS = -120.0;
    outAnalysis->outroRMSdBFS = -120.0;
    outAnalysis->introVocalStartSeconds = -1.0;
    outAnalysis->outroVocalEndSeconds = -1.0;

    if (!windows || windowCount == 0 || !std::isfinite(sampleRate) || sampleRate <= 0.0) {
        return false;
    }

    auto tStart = std::chrono::steady_clock::now();

    double maxEndSeconds = 0.0;
    bool hasAnySamples = false;
    for (size_t w = 0; w < windowCount; ++w) {
        if (windows[w].samples && windows[w].frameCount >= kFFTSize) {
            hasAnySamples = true;
        }
        double endS = windows[w].startSeconds + static_cast<double>(windows[w].frameCount) / sampleRate;
        if (endS > maxEndSeconds) maxEndSeconds = endS;
    }
    if (!hasAnySamples) {
        return false;
    }

    const double duration = (std::isfinite(totalDurationSeconds) && totalDurationSeconds > 0.0)
                                ? totalDurationSeconds
                                : maxEndSeconds;
    outAnalysis->durationSeconds = duration;
    outAnalysis->sampleRate = sampleRate;

    const double fps = sampleRate / static_cast<double>(kHopSize);
    const double binHz = sampleRate / static_cast<double>(kFFTSize);

    const size_t kFluxLo = std::max<size_t>(1, static_cast<size_t>(std::floor(40.0 / binHz)));
    const size_t kFluxHi = std::min<size_t>(kHalfFFT - 1, static_cast<size_t>(std::ceil(8000.0 / binHz)));

    const size_t kTotalLo = std::max<size_t>(1, static_cast<size_t>(std::floor(40.0 / binHz)));
    const size_t kTotalHi = std::min<size_t>(kHalfFFT - 1, static_cast<size_t>(std::ceil(10000.0 / binHz)));

    const size_t kVocLo = std::max<size_t>(1, static_cast<size_t>(std::floor(300.0 / binHz)));
    const size_t kVocHi = std::min<size_t>(kHalfFFT - 1, static_cast<size_t>(std::ceil(3400.0 / binHz)));

    const float magNormScale = 1.0f / (static_cast<float>(kFFTSize) * 0.25f);

    STFTProcessor stft;
    BiquadDouble kStage1, kStage2;
    configureBS1770KWeighting(sampleRate, kStage1, kStage2);

    const size_t lufsBlockSamples = std::max<size_t>(1, static_cast<size_t>(std::llround(0.4 * sampleRate)));
    const size_t lufsHopSamples = std::max<size_t>(1, static_cast<size_t>(std::llround(0.1 * sampleRate)));

    double globalPeak = 0.0;
    std::vector<double> lufsBlockPowers;
    lufsBlockPowers.reserve(512);

    std::vector<WindowFeatures> winFeatures(windowCount);

    // Reusable per-window buffers
    std::vector<float> prevLogMag(kHalfFFT, 0.0f);
    std::vector<float> flux;
    std::vector<double> fluxPrefix;
    std::vector<float> vocRatioArr;
    std::vector<float> tonalityArr;
    std::vector<float> peakFreqArr;
    std::vector<float> vocRmsArr;
    std::vector<float> frameRmsDBArr;
    std::vector<double> kwSq;

    for (size_t w = 0; w < windowCount; ++w) {
        const SGAutoMixPCMWindow &win = windows[w];
        WindowFeatures &wf = winFeatures[w];
        wf.startSeconds = win.startSeconds;
        wf.durationSeconds = static_cast<double>(win.frameCount) / sampleRate;

        if (!win.samples || win.frameCount == 0) continue;

        // 1. True peak, window RMS, and K-weighted squared samples for BS.1770-4 LUFS
        kStage1.reset();
        kStage2.reset();
        kwSq.resize(win.frameCount);
        double winSumSq = 0.0;

        for (size_t i = 0; i < win.frameCount; ++i) {
            double s = static_cast<double>(win.samples[i]);
            double absS = std::fabs(s);
            if (absS > globalPeak) globalPeak = absS;
            winSumSq += s * s;

            double y = kStage2.process(kStage1.process(s));
            kwSq[i] = y * y;
        }

        double winRMS = std::sqrt(winSumSq / static_cast<double>(win.frameCount));
        wf.rmsDBFS = (winRMS > 1e-12) ? (20.0 * std::log10(winRMS)) : -120.0;

        // Extract 400 ms LUFS blocks with 100 ms hop via prefix sum
        if (win.frameCount >= lufsBlockSamples) {
            std::vector<double> kwPrefix(win.frameCount + 1, 0.0);
            for (size_t i = 0; i < win.frameCount; ++i) {
                kwPrefix[i + 1] = kwPrefix[i] + kwSq[i];
            }
            for (size_t pos = 0; pos + lufsBlockSamples <= win.frameCount; pos += lufsHopSamples) {
                double meanSq = (kwPrefix[pos + lufsBlockSamples] - kwPrefix[pos]) /
                                static_cast<double>(lufsBlockSamples);
                lufsBlockPowers.push_back(meanSq);
            }
        }

        if (win.frameCount < kFFTSize) continue;

        const size_t numFrames = (win.frameCount - kFFTSize) / kHopSize + 1;
        flux.assign(numFrames, 0.0f);
        vocRatioArr.assign(numFrames, 0.0f);
        tonalityArr.assign(numFrames, 0.0f);
        peakFreqArr.assign(numFrames, 0.0f);
        vocRmsArr.assign(numFrames, 0.0f);
        frameRmsDBArr.assign(numFrames, -120.0f);
        std::fill(prevLogMag.begin(), prevLogMag.end(), 0.0f);

        for (size_t t = 0; t < numFrames; ++t) {
            const float *frame = win.samples + t * kHopSize;
            stft.computePowerSpectrum(frame);

            // Frame RMS
            double frameSq = 0.0;
            for (size_t i = 0; i < kFFTSize; ++i) {
                double v = static_cast<double>(frame[i]);
                frameSq += v * v;
            }
            double frameRms = std::sqrt(frameSq / static_cast<double>(kFFTSize));
            frameRmsDBArr[t] = (frameRms > 1e-12) ? static_cast<float>(20.0 * std::log10(frameRms)) : -120.0f;

            // Spectral flux (40 - 8000 Hz) using fast log1p(10 * sqrt(p) * magNormScale)
            const float c2 = 100.0f * magNormScale * magNormScale;
            float fSum = 0.0f;
            for (size_t k = kFluxLo; k <= kFluxHi; ++k) {
                float lm = 0.5f * fastLog2(1.0f + c2 * stft.mags[k]);
                float diff = lm - prevLogMag[k];
                if (diff > 0.0f) fSum += diff;
                prevLogMag[k] = lm;
            }
            flux[t] = fSum;

            // Vocal-band features (300 - 3400 Hz)
            double totalEnergy = 0.0;
            for (size_t k = kTotalLo; k <= kTotalHi; ++k) {
                totalEnergy += static_cast<double>(stft.mags[k]);
            }

            double vocEnergy = 0.0;
            double log2Sum = 0.0;
            size_t vocBins = kVocHi - kVocLo + 1;
            size_t bestBin = kVocLo;
            float bestMag = -1.0f;

            for (size_t k = kVocLo; k <= kVocHi; ++k) {
                float p = stft.mags[k];
                vocEnergy += static_cast<double>(p);
                log2Sum += static_cast<double>(fastLog2(p + 1e-18f));
                if (p > bestMag) {
                    bestMag = p;
                    bestBin = k;
                }
            }

            vocRatioArr[t] = static_cast<float>(vocEnergy / (totalEnergy + 1e-12));
            vocRmsArr[t] = static_cast<float>(std::sqrt(vocEnergy / static_cast<double>(vocBins)));

            double arithMean = vocEnergy / static_cast<double>(vocBins) + 1e-18;
            double geomMean = std::exp2(log2Sum / static_cast<double>(vocBins));
            double flatness = geomMean / arithMean;
            tonalityArr[t] = clampFloat(static_cast<float>(1.0 - flatness / 0.5), 0.0f, 1.0f);

            // Parabolic interpolation around dominant vocal-band peak
            double binOffset = 0.0;
            if (bestBin > kVocLo && bestBin < kVocHi) {
                double pL = std::log(static_cast<double>(stft.mags[bestBin - 1]) + 1e-18);
                double pC = std::log(static_cast<double>(stft.mags[bestBin]) + 1e-18);
                double pR = std::log(static_cast<double>(stft.mags[bestBin + 1]) + 1e-18);
                double denom = pL - 2.0 * pC + pR;
                if (std::fabs(denom) > 1e-12) {
                    binOffset = clampDouble(0.5 * (pL - pR) / denom, -0.5, 0.5);
                }
            }
            peakFreqArr[t] = static_cast<float>((static_cast<double>(bestBin) + binOffset) * binHz);
        }

        // Adaptive local mean subtraction (~0.5 s window) for onset envelope
        wf.onset.resize(numFrames);
        fluxPrefix.assign(numFrames + 1, 0.0);
        for (size_t t = 0; t < numFrames; ++t) {
            fluxPrefix[t + 1] = fluxPrefix[t] + static_cast<double>(flux[t]);
        }
        const size_t halfOnsetWin = std::max<size_t>(1, static_cast<size_t>(std::llround(0.25 * fps)));
        for (size_t t = 0; t < numFrames; ++t) {
            size_t lo = (t > halfOnsetWin) ? (t - halfOnsetWin) : 0;
            size_t hi = std::min(numFrames - 1, t + halfOnsetWin);
            double localMean = (fluxPrefix[hi + 1] - fluxPrefix[lo]) / static_cast<double>(hi - lo + 1);
            float val = static_cast<float>(static_cast<double>(flux[t]) - localMean);
            wf.onset[t] = val > 0.0f ? val : 0.0f;
        }

        // Temporal pitch continuity (~0.15 s smoothing)
        std::vector<float> pitchContRaw(numFrames, 0.0f);
        for (size_t t = 1; t < numFrames; ++t) {
            if (frameRmsDBArr[t] > -45.0f && frameRmsDBArr[t - 1] > -45.0f &&
                peakFreqArr[t] > 0.0f && peakFreqArr[t - 1] > 0.0f) {
                float octDiff = std::fabs(std::log2(peakFreqArr[t] / peakFreqArr[t - 1]));
                if (octDiff < 0.15f) {
                    pitchContRaw[t] = 1.0f;
                }
            }
        }
        std::vector<double> pcPrefix(numFrames + 1, 0.0);
        for (size_t t = 0; t < numFrames; ++t) {
            pcPrefix[t + 1] = pcPrefix[t] + static_cast<double>(pitchContRaw[t]);
        }
        const size_t halfContWin = std::max<size_t>(1, static_cast<size_t>(std::llround(0.075 * fps)));
        std::vector<float> pitchCont(numFrames, 0.0f);
        for (size_t t = 0; t < numFrames; ++t) {
            size_t lo = (t > halfContWin) ? (t - halfContWin) : 0;
            size_t hi = std::min(numFrames - 1, t + halfContWin);
            pitchCont[t] = static_cast<float>((pcPrefix[hi + 1] - pcPrefix[lo]) / static_cast<double>(hi - lo + 1));
        }

        // 4-8 Hz vibrato/syllabic modulation over ~0.5 s sliding window
        const size_t vibWin = std::max<size_t>(16, static_cast<size_t>(std::llround(0.5 * fps)));
        const size_t halfVib = vibWin / 2;
        std::vector<float> vibBuf(vibWin, 0.0f);
        std::vector<float> vibratoScore(numFrames, 0.0f);
        static constexpr double kVibFreqs[4] = {4.5, 5.5, 6.5, 7.5};
        double vibCoeffs[4];
        for (int vi = 0; vi < 4; ++vi) {
            vibCoeffs[vi] = 2.0 * std::cos(2.0 * kPi * kVibFreqs[vi] / fps);
        }

        for (size_t t = 0; t < numFrames; t += 2) {
            if (frameRmsDBArr[t] <= -45.0f || vocRatioArr[t] <= 0.15f || tonalityArr[t] <= 0.10f) {
                continue;
            }
            size_t lo = (t > halfVib) ? (t - halfVib) : 0;
            size_t hi = std::min(numFrames, lo + vibWin);
            lo = (hi >= vibWin) ? (hi - vibWin) : 0;
            size_t len = hi - lo;
            if (len < 16) continue;

            double meanE = 0.0;
            for (size_t i = 0; i < len; ++i) {
                meanE += static_cast<double>(vocRmsArr[lo + i]);
            }
            meanE /= static_cast<double>(len);

            double totalVarSq = 0.0;
            for (size_t i = 0; i < len; ++i) {
                float d = (vocRmsArr[lo + i] - static_cast<float>(meanE)) / static_cast<float>(meanE + 1e-6);
                vibBuf[i] = d;
                totalVarSq += static_cast<double>(d * d);
            }
            if (totalVarSq < 1e-6) continue;

            double maxModRatio = 0.0;
            double denom = std::sqrt(totalVarSq * static_cast<double>(len) * 0.5);
            for (int vi = 0; vi < 4; ++vi) {
                double mag = goertzelMagnitudeWithCoeff(vibBuf.data(), len, vibCoeffs[vi]);
                double ratio = mag / (denom + 1e-9);
                if (ratio > maxModRatio) maxModRatio = ratio;
            }
            float vs = clampFloat(static_cast<float>(maxModRatio * 1.5), 0.0f, 1.0f);
            vibratoScore[t] = vs;
            if (t + 1 < numFrames) vibratoScore[t + 1] = vs;
        }

        // Combine into per-frame vocal score and smooth (~0.4 s)
        std::vector<float> rawScore(numFrames, 0.0f);
        for (size_t t = 0; t < numFrames; ++t) {
            if (frameRmsDBArr[t] <= -45.0f) continue;
            float base = clampFloat((vocRatioArr[t] - 0.15f) / 0.45f, 0.0f, 1.0f) * tonalityArr[t];
            rawScore[t] = clampFloat(base * (0.45f + 0.35f * pitchCont[t] + 0.20f * vibratoScore[t]), 0.0f, 1.0f);
        }

        std::vector<double> scorePrefix(numFrames + 1, 0.0);
        for (size_t t = 0; t < numFrames; ++t) {
            scorePrefix[t + 1] = scorePrefix[t] + static_cast<double>(rawScore[t]);
        }
        const size_t halfSmooth = std::max<size_t>(1, static_cast<size_t>(std::llround(0.2 * fps)));
        wf.frameScore.resize(numFrames);
        for (size_t t = 0; t < numFrames; ++t) {
            size_t lo = (t > halfSmooth) ? (t - halfSmooth) : 0;
            size_t hi = std::min(numFrames - 1, t + halfSmooth);
            wf.frameScore[t] = static_cast<float>((scorePrefix[hi + 1] - scorePrefix[lo]) /
                                                  static_cast<double>(hi - lo + 1));
        }
    }

    // 2. Global BS.1770-4 Gated LUFS & True Peak
    outAnalysis->truePeakDBFS = (globalPeak > 1e-12) ? (20.0 * std::log10(globalPeak)) : -120.0;
    outAnalysis->introRMSdBFS = winFeatures.front().rmsDBFS;
    outAnalysis->outroRMSdBFS = winFeatures.back().rmsDBFS;

    if (!lufsBlockPowers.empty()) {
        double absSum = 0.0;
        size_t absCount = 0;
        for (double p : lufsBlockPowers) {
            double lufs = -0.691 + 10.0 * std::log10(p + 1e-18);
            if (lufs >= -70.0) {
                absSum += p;
                ++absCount;
            }
        }
        if (absCount > 0) {
            double absMeanPower = absSum / static_cast<double>(absCount);
            double relGate = -0.691 + 10.0 * std::log10(absMeanPower + 1e-18) - 10.0;
            double relSum = 0.0;
            size_t relCount = 0;
            for (double p : lufsBlockPowers) {
                double lufs = -0.691 + 10.0 * std::log10(p + 1e-18);
                if (lufs >= -70.0 && lufs >= relGate) {
                    relSum += p;
                    ++relCount;
                }
            }
            if (relCount > 0) {
                outAnalysis->integratedLUFS = -0.691 + 10.0 * std::log10((relSum / static_cast<double>(relCount)) + 1e-18);
            }
        }
    }

    // 3. Tempo / Beatgrid via combined onset autocorrelation across windows
    const size_t lagMin = std::max<size_t>(2, static_cast<size_t>(std::floor(60.0 * fps / 190.0)));
    const size_t lagMax = std::max<size_t>(lagMin + 2, static_cast<size_t>(std::ceil(60.0 * fps / 55.0)));
    const size_t acfLo = std::max<size_t>(1, lagMin / 2);
    const size_t acfHi = lagMax * 8 + 4;

    std::vector<double> acfSum(acfHi + 1, 0.0);
    std::vector<double> acfWeight(acfHi + 1, 0.0);

    for (const WindowFeatures &wf : winFeatures) {
        const size_t n = wf.onset.size();
        if (n <= lagMin + 2) continue;

        double totalE = 0.0;
        for (size_t i = 0; i < n; ++i) {
            double v = static_cast<double>(wf.onset[i]);
            totalE += v * v;
        }
        if (totalE < 1e-9) continue;

        size_t maxLagWin = std::min(acfHi, n / 2);
        for (size_t lag = acfLo; lag <= maxLagWin; ++lag) {
            double dot = 0.0;
            const float *a = wf.onset.data();
            const float *b = wf.onset.data() + lag;
            const size_t len = n - lag;
            for (size_t i = 0; i < len; ++i) {
                dot += static_cast<double>(a[i]) * static_cast<double>(b[i]);
            }
            // Scale by n / len to avoid bias against longer lags, normalized by total energy
            double r = (dot / totalE) * (static_cast<double>(n) / static_cast<double>(len));
            double w = static_cast<double>(len);
            acfSum[lag] += r * w;
            acfWeight[lag] += w;
        }
    }

    std::vector<double> R(acfHi + 1, 0.0);
    for (size_t lag = acfLo; lag <= acfHi; ++lag) {
        if (acfWeight[lag] > 0.0) {
            R[lag] = acfSum[lag] / acfWeight[lag];
        }
    }

    std::vector<double> combScore(lagMax + 2, 0.0);
    size_t bestLag = lagMin;
    double bestComb = -1.0;

    for (size_t lag = lagMin; lag <= lagMax; ++lag) {
        double r0 = R[lag];
        double r2 = (2 * lag <= acfHi) ? R[2 * lag] : 0.0;
        double rHalf = (lag / 2 >= acfLo) ? R[lag / 2] : 0.0;
        double comb = r0 + 0.5 * r2 + 0.25 * rHalf;

        double bpmL = 60.0 * fps / static_cast<double>(lag);
        double logDist = std::log2(bpmL / 118.0) / 0.65;
        double prior = std::exp(-0.5 * logDist * logDist);
        double score = comb * prior;
        combScore[lag] = score;

        if (score > bestComb) {
            bestComb = score;
            bestLag = lag;
        }
    }

    auto interpR = [&](double fLag) -> double {
        if (fLag < static_cast<double>(acfLo + 1) || fLag > static_cast<double>(acfHi - 2)) {
            if (fLag < static_cast<double>(acfLo) || fLag > static_cast<double>(acfHi)) return 0.0;
            size_t i0 = static_cast<size_t>(fLag);
            double frac = fLag - static_cast<double>(i0);
            double v0 = R[i0];
            double v1 = (i0 + 1 <= acfHi) ? R[i0 + 1] : v0;
            return v0 + frac * (v1 - v0);
        }
        size_t i1 = static_cast<size_t>(fLag);
        double t = fLag - static_cast<double>(i1);
        double p0 = R[i1 - 1], p1 = R[i1], p2 = R[i1 + 1], p3 = R[i1 + 2];
        double a = -0.5 * p0 + 1.5 * p1 - 1.5 * p2 + 0.5 * p3;
        double b = p0 - 2.5 * p1 + 2.0 * p2 - 0.5 * p3;
        double c = -0.5 * p0 + 0.5 * p2;
        double d = p1;
        return ((a * t + b) * t + c) * t + d;
    };

    double exactLag = static_cast<double>(bestLag);
    double bestFineScore = -1.0;
    double loSearch = std::max(static_cast<double>(lagMin), static_cast<double>(bestLag) - 1.0);
    double hiSearch = std::min(static_cast<double>(lagMax), static_cast<double>(bestLag) + 1.0);
    for (double fLag = loSearch; fLag <= hiSearch + 1e-6; fLag += 0.025) {
        double r0 = interpR(fLag);
        double r2 = interpR(2.0 * fLag);
        double r4 = interpR(4.0 * fLag);
        double r8 = interpR(8.0 * fLag);
        double rHalf = interpR(0.5 * fLag);
        double comb = r0 + 0.5 * r2 + 0.35 * r4 + 0.35 * r8 + 0.25 * rHalf;
        double bpmL = 60.0 * fps / fLag;
        double logDist = std::log2(bpmL / 118.0) / 0.65;
        double score = comb * std::exp(-0.5 * logDist * logDist);
        if (score > bestFineScore) {
            bestFineScore = score;
            exactLag = fLag;
        }
    }

    double rawBPM = (exactLag > 0.0) ? (60.0 * fps / exactLag) : 120.0;
    double finalBPM = SGAutoMixFoldBPMToReference(rawBPM, referenceBPM, nullptr, nullptr);
    outAnalysis->bpm = finalBPM;
    outAnalysis->bpmConfidence = clampDouble(R[bestLag], 0.0, 1.0);
    outAnalysis->beatPeriodSeconds = (finalBPM > 0.0) ? (60.0 / finalBPM) : 0.5;

    // Beatgrids for intro and outro windows
    outAnalysis->introBeatCount = extractBeatsForWindow(
        winFeatures.front(), outAnalysis->beatPeriodSeconds, fps,
        outAnalysis->introBeats, SG_AUTOMIX_LOCAL_MAX_BEATS);
    outAnalysis->outroBeatCount = extractBeatsForWindow(
        winFeatures.back(), outAnalysis->beatPeriodSeconds, fps,
        outAnalysis->outroBeats, SG_AUTOMIX_LOCAL_MAX_BEATS);
    outAnalysis->firstBeatSeconds = (outAnalysis->introBeatCount > 0) ? outAnalysis->introBeats[0] : 0.0;

    // 4. Hysteresis vocal segmentation across windows
    std::vector<SGAutoMixVocalSegment> segments;
    double introVocalSec = 0.0;
    double outroVocalSec = 0.0;

    for (size_t w = 0; w < windowCount; ++w) {
        const WindowFeatures &wf = winFeatures[w];
        const size_t n = wf.frameScore.size();
        if (n == 0) continue;

        bool active = false;
        size_t segStart = 0;
        double segConfSum = 0.0;
        std::vector<SGAutoMixVocalSegment> winSegs;

        for (size_t t = 0; t < n; ++t) {
            float sc = wf.frameScore[t];
            if (!active) {
                if (sc >= 0.45f) {
                    active = true;
                    segStart = t;
                    segConfSum = sc;
                }
            } else {
                segConfSum += sc;
                if (sc < 0.30f) {
                    active = false;
                    double sTime = wf.startSeconds + static_cast<double>(segStart) / fps;
                    double eTime = wf.startSeconds + static_cast<double>(t) / fps;
                    double avgConf = segConfSum / static_cast<double>(t - segStart + 1);
                    winSegs.push_back({sTime, eTime, avgConf});
                }
            }
        }
        if (active) {
            double sTime = wf.startSeconds + static_cast<double>(segStart) / fps;
            double eTime = wf.startSeconds + static_cast<double>(n) / fps;
            double avgConf = segConfSum / static_cast<double>(n - segStart);
            winSegs.push_back({sTime, eTime, avgConf});
        }

        // Merge gaps < 0.5 s
        std::vector<SGAutoMixVocalSegment> merged;
        for (const auto &seg : winSegs) {
            if (!merged.empty() && (seg.startSeconds - merged.back().endSeconds) < 0.5) {
                double d1 = merged.back().endSeconds - merged.back().startSeconds;
                double d2 = seg.endSeconds - seg.startSeconds;
                merged.back().confidence = (merged.back().confidence * d1 + seg.confidence * d2) /
                                           std::max(1e-6, d1 + d2);
                merged.back().endSeconds = seg.endSeconds;
            } else {
                merged.push_back(seg);
            }
        }

        // Drop segments < 0.35 s
        for (const auto &seg : merged) {
            if ((seg.endSeconds - seg.startSeconds) < 0.35) continue;
            if (w == 0) {
                introVocalSec += (seg.endSeconds - seg.startSeconds);
                if (outAnalysis->introVocalStartSeconds < 0.0) {
                    outAnalysis->introVocalStartSeconds = seg.startSeconds;
                }
            }
            if (w == windowCount - 1) {
                outroVocalSec += (seg.endSeconds - seg.startSeconds);
                outAnalysis->outroVocalEndSeconds = seg.endSeconds;
            }
            segments.push_back(seg);
        }
    }

    if (winFeatures.front().durationSeconds > 0.0) {
        outAnalysis->introVocalRatio = clampDouble(introVocalSec / winFeatures.front().durationSeconds, 0.0, 1.0);
    }
    if (winFeatures.back().durationSeconds > 0.0) {
        outAnalysis->outroVocalRatio = clampDouble(outroVocalSec / winFeatures.back().durationSeconds, 0.0, 1.0);
    }

    outAnalysis->vocalSegmentCount = std::min<size_t>(segments.size(), SG_AUTOMIX_LOCAL_MAX_VOCAL_SEGMENTS);
    for (size_t i = 0; i < outAnalysis->vocalSegmentCount; ++i) {
        outAnalysis->vocalSegments[i] = segments[i];
    }

    // 5. Beat-aligned cue recommendations
    double mixIn = (outAnalysis->introBeatCount > 0) ? outAnalysis->introBeats[0] : 0.0;
    if (outAnalysis->introVocalStartSeconds >= 4.0 && outAnalysis->introBeatCount > 0) {
        double target = std::max(0.0, outAnalysis->introVocalStartSeconds - 4.0);
        double bestBeat = outAnalysis->introBeats[0];
        for (size_t i = 0; i < outAnalysis->introBeatCount; ++i) {
            double b = outAnalysis->introBeats[i];
            if (b < outAnalysis->introVocalStartSeconds - 0.5 && b <= target + outAnalysis->beatPeriodSeconds) {
                bestBeat = b;
            }
        }
        mixIn = bestBeat;
    }
    outAnalysis->recommendedMixInSeconds = mixIn;

    double minOut = std::max(0.0, duration - 40.0);
    double maxOut = std::max(0.0, duration - 4.0);
    double targetOut = (outAnalysis->outroVocalEndSeconds >= 0.0)
                           ? outAnalysis->outroVocalEndSeconds
                           : std::max(0.0, duration - 16.0);
    targetOut = clampDouble(targetOut, minOut, maxOut);

    if (outAnalysis->outroBeatCount > 0) {
        double bestBeat = outAnalysis->outroBeats[0];
        double bestDist = INFINITY;
        for (size_t i = 0; i < outAnalysis->outroBeatCount; ++i) {
            double b = outAnalysis->outroBeats[i];
            if (b < minOut || b > maxOut) continue;
            double d = std::fabs(b - targetOut);
            if (d < bestDist) {
                bestDist = d;
                bestBeat = b;
            }
        }
        if (std::isfinite(bestDist)) {
            targetOut = bestBeat;
        }
    }
    outAnalysis->recommendedMixOutSeconds = targetOut;

    auto tEnd = std::chrono::steady_clock::now();
    outAnalysis->analysisDurationMs =
        std::chrono::duration<double, std::milli>(tEnd - tStart).count();
    outAnalysis->valid = true;
    return true;
}

#ifdef __OBJC__

static bool readWindowWithExtAudioFile(ExtAudioFileRef extFile,
                                        double fileSampleRate,
                                        double startSeconds,
                                        double durationSeconds,
                                        std::vector<float> &outSamples) {
    outSamples.clear();
    if (!extFile || fileSampleRate <= 0.0 || durationSeconds <= 0.0) return false;

    SInt64 seekFrame = static_cast<SInt64>(std::llround(startSeconds * fileSampleRate));
    if (seekFrame < 0) seekFrame = 0;

    OSStatus status = ExtAudioFileSeek(extFile, seekFrame);
    if (status != noErr) return false;

    const size_t targetClientFrames = static_cast<size_t>(std::llround(durationSeconds * SG_AUTOMIX_LOCAL_SAMPLE_RATE));
    if (targetClientFrames == 0) return false;

    outSamples.reserve(targetClientFrames);
    const UInt32 chunkFrames = 4096;
    std::vector<float> chunk(chunkFrames);

    while (outSamples.size() < targetClientFrames) {
        UInt32 framesToRead = static_cast<UInt32>(
            std::min<size_t>(chunkFrames, targetClientFrames - outSamples.size()));

        AudioBufferList abl;
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = 1;
        abl.mBuffers[0].mDataByteSize = framesToRead * sizeof(float);
        abl.mBuffers[0].mData = chunk.data();

        UInt32 ioFrames = framesToRead;
        status = ExtAudioFileRead(extFile, &ioFrames, &abl);
        if (status != noErr || ioFrames == 0) break;

        outSamples.insert(outSamples.end(), chunk.begin(), chunk.begin() + ioFrames);
    }

    return !outSamples.empty();
}

@implementation SGAutoMixLocalAnalyzer

+ (BOOL)analyzeFileURL:(NSURL *)fileURL
          referenceBPM:(double)referenceBPM
                result:(SGAutoMixLocalAnalysis *)outResult {
    if (!fileURL || !outResult) return NO;
    std::memset(outResult, 0, sizeof(*outResult));
    outResult->integratedLUFS = NAN;

    ExtAudioFileRef extFile = nullptr;
    OSStatus status = ExtAudioFileOpenURL((__bridge CFURLRef)fileURL, &extFile);
    if (status != noErr || !extFile) {
        return NO;
    }

    AudioStreamBasicDescription fileFormat = {};
    UInt32 propSize = sizeof(fileFormat);
    status = ExtAudioFileGetProperty(extFile, kExtAudioFileProperty_FileDataFormat, &propSize, &fileFormat);
    if (status != noErr || fileFormat.mSampleRate <= 0.0) {
        ExtAudioFileDispose(extFile);
        return NO;
    }

    SInt64 totalFileFrames = 0;
    propSize = sizeof(totalFileFrames);
    status = ExtAudioFileGetProperty(extFile, kExtAudioFileProperty_FileLengthFrames, &propSize, &totalFileFrames);
    if (status != noErr || totalFileFrames <= 0) {
        ExtAudioFileDispose(extFile);
        return NO;
    }

    AudioStreamBasicDescription clientFormat = {};
    clientFormat.mSampleRate = SG_AUTOMIX_LOCAL_SAMPLE_RATE;
    clientFormat.mFormatID = kAudioFormatLinearPCM;
    clientFormat.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    clientFormat.mBytesPerPacket = sizeof(float);
    clientFormat.mFramesPerPacket = 1;
    clientFormat.mBytesPerFrame = sizeof(float);
    clientFormat.mChannelsPerFrame = 1;
    clientFormat.mBitsPerChannel = 32;

    status = ExtAudioFileSetProperty(extFile, kExtAudioFileProperty_ClientDataFormat, sizeof(clientFormat), &clientFormat);
    if (status != noErr) {
        ExtAudioFileDispose(extFile);
        return NO;
    }

    const double totalDuration = static_cast<double>(totalFileFrames) / fileFormat.mSampleRate;
    struct WindowSpec {
        double start;
        double dur;
    };
    std::vector<WindowSpec> specs;

    if (totalDuration <= 45.0) {
        specs.push_back({0.0, totalDuration});
    } else if (totalDuration <= 90.0) {
        specs.push_back({0.0, 45.0});
        specs.push_back({std::max(0.0, totalDuration - 45.0), 45.0});
    } else {
        specs.push_back({0.0, 45.0});
        if (totalDuration >= 105.0) {
            double interiorStart = 45.0;
            double interiorEnd = totalDuration - 50.0;
            double span = interiorEnd - interiorStart;
            specs.push_back({interiorStart + span * 0.20, 5.0});
            specs.push_back({interiorStart + span * 0.50, 5.0});
            specs.push_back({interiorStart + span * 0.80, 5.0});
        } else {
            specs.push_back({std::max(0.0, totalDuration * 0.35 - 2.5), 5.0});
            specs.push_back({std::max(0.0, totalDuration * 0.50 - 2.5), 5.0});
            specs.push_back({std::max(0.0, totalDuration * 0.65 - 2.5), 5.0});
        }
        specs.push_back({std::max(0.0, totalDuration - 45.0), 45.0});
    }

    std::vector<std::vector<float>> buffers(specs.size());
    std::vector<SGAutoMixPCMWindow> pcmWindows;
    pcmWindows.reserve(specs.size());

    for (size_t i = 0; i < specs.size(); ++i) {
        if (readWindowWithExtAudioFile(extFile, fileFormat.mSampleRate, specs[i].start, specs[i].dur, buffers[i])) {
            SGAutoMixPCMWindow w;
            w.samples = buffers[i].data();
            w.frameCount = buffers[i].size();
            w.startSeconds = specs[i].start;
            pcmWindows.push_back(w);
        }
    }

    ExtAudioFileDispose(extFile);

    if (pcmWindows.empty()) return NO;
    return SGAutoMixAnalyzePCMWindows(pcmWindows.data(),
                                      pcmWindows.size(),
                                      totalDuration,
                                      SG_AUTOMIX_LOCAL_SAMPLE_RATE,
                                      referenceBPM,
                                      outResult) ? YES : NO;
}

+ (void)analyzeFileURL:(NSURL *)fileURL
          referenceBPM:(double)referenceBPM
            completion:(void (^)(BOOL success, SGAutoMixLocalAnalysis result))completion {
    if (!completion) return;
    NSURL *urlCopy = [fileURL copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        SGAutoMixLocalAnalysis res;
        BOOL ok = [self analyzeFileURL:urlCopy referenceBPM:referenceBPM result:&res];
        completion(ok, res);
    });
}

@end

#endif // __OBJC__
