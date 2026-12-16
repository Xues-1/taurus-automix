#ifdef __OBJC__
#import "SGAutoMixHandover.h"
#else
#include "SGAutoMixHandover.h"
#endif

#include <algorithm>
#include <cmath>
#include <vector>

#if defined(__APPLE__)
#include <Accelerate/Accelerate.h>
#endif

namespace {

static constexpr float kHandoverPiF = 3.14159265358979323846f;

static float computeRMS(const float *buf, size_t n) {
    if (!buf || n == 0) return 0.0f;
    double sumSq = 0.0;
    for (size_t i = 0; i < n; ++i) {
        const double v = static_cast<double>(buf[i]);
        sumSq += v * v;
    }
    return static_cast<float>(std::sqrt(sumSq / static_cast<double>(n)));
}

static void computeFirstDiff(const float *in, size_t n, std::vector<float> &out) {
    out.resize(n);
    if (n == 0) return;
    out[0] = 0.0f;
    for (size_t i = 1; i < n; ++i) {
        out[i] = in[i] - in[i - 1];
    }
}

static void decimate4xBoxcar(const std::vector<float> &in, std::vector<float> &out) {
    const size_t n = in.size();
    const size_t m = n / 4;
    out.resize(m);
    for (size_t k = 0; k < m; ++k) {
        const size_t c = k * 4 + 1;
        if (c >= 3 && c + 3 < n) {
            out[k] = (in[c - 3] + 2.0f * in[c - 2] + 3.0f * in[c - 1] + 4.0f * in[c]
                    + 3.0f * in[c + 1] + 2.0f * in[c + 2] + in[c + 3]) * (1.0f / 16.0f);
        } else {
            const size_t base = k * 4;
            out[k] = 0.25f * (in[base] + in[base + 1] + in[base + 2] + in[base + 3]);
        }
    }
}

static float computeFullRateNCC(const std::vector<float> &dT, const std::vector<float> &dW,
                                size_t lag, float meanT, float normT) {
    const size_t n = dT.size();
    double sumW = 0.0;
    double sumSqW = 0.0;
    double dot = 0.0;
    for (size_t i = 0; i < n; ++i) {
        const double w = static_cast<double>(dW[lag + i]);
        const double t = static_cast<double>(dT[i] - meanT);
        sumW += w;
        sumSqW += w * w;
        dot += t * w;
    }
    const double varW = std::max(0.0, sumSqW - (sumW * sumW) / static_cast<double>(n));
    const double denom = static_cast<double>(normT) * std::sqrt(varW);
    if (denom <= 1e-12) return 0.0f;
    return static_cast<float>(dot / denom);
}

} // namespace

extern "C" void SGAutoMixCosineFadeGains(float progress, float *outGainA, float *outGainB) {
    const float p = std::min(1.0f, std::max(0.0f, progress));
    const float gA = 0.5f * (1.0f + std::cos(kHandoverPiF * p));
    const float gB = 1.0f - gA;
    if (outGainA) *outGainA = gA;
    if (outGainB) *outGainB = gB;
}

extern "C" void SGAutoMixEqualPowerFadeGains(float progress, float *outGainA, float *outGainB) {
    const float p = std::min(1.0f, std::max(0.0f, progress));
    const float angle = 0.5f * kHandoverPiF * p;
    if (outGainA) *outGainA = std::cos(angle);
    if (outGainB) *outGainB = std::sin(angle);
}

extern "C" SGAutoMixHandoverMatch SGAutoMixMatchHandover(const float *templateMono, size_t templateLen,
                                                         const float *windowMono, size_t windowLen,
                                                         double sampleRate) {
    SGAutoMixHandoverMatch result{};
    result.locked = false;
    result.bestLagSamples = 0;
    result.ncc = 0.0f;
    result.sidelobeRatio = 0.0f;
    result.templateRMS = computeRMS(templateMono, templateLen);
    result.windowRMS = computeRMS(windowMono, windowLen);
    result.fadeDurationSec = kSGAutoMixHandoverFallbackFadeSec;

    if (!templateMono || !windowMono || templateLen < 32 || windowLen < templateLen + 16) {
        return result;
    }
    if (result.templateRMS <= kSGAutoMixHandoverMinRMS || result.windowRMS <= kSGAutoMixHandoverMinRMS) {
        return result;
    }

    std::vector<float> dT, dW;
    computeFirstDiff(templateMono, templateLen, dT);
    computeFirstDiff(windowMono, windowLen, dW);

    std::vector<float> decimT, decimW;
    decimate4xBoxcar(dT, decimT);
    decimate4xBoxcar(dW, decimW);

    const size_t Lt = decimT.size();
    const size_t Lw = decimW.size();
    if (Lt < 8 || Lw <= Lt) {
        return result;
    }

    double sumT = 0.0;
    for (float v : decimT) sumT += static_cast<double>(v);
    const float meanDecimT = static_cast<float>(sumT / static_cast<double>(Lt));

    double normSqT = 0.0;
    for (size_t i = 0; i < Lt; ++i) {
        decimT[i] -= meanDecimT;
        normSqT += static_cast<double>(decimT[i]) * static_cast<double>(decimT[i]);
    }
    const double normDecimT = std::sqrt(normSqT);
    if (normDecimT <= 1e-9) {
        return result;
    }

    const size_t numLags = Lw - Lt + 1;
    std::vector<float> rawCorr(numLags, 0.0f);

#if defined(__APPLE__)
    vDSP_conv(decimW.data(), 1, decimT.data(), 1, rawCorr.data(), 1,
              static_cast<vDSP_Length>(numLags), static_cast<vDSP_Length>(Lt));
#else
    for (size_t lag = 0; lag < numLags; ++lag) {
        double acc = 0.0;
        for (size_t i = 0; i < Lt; ++i) {
            acc += static_cast<double>(decimW[lag + i]) * static_cast<double>(decimT[i]);
        }
        rawCorr[lag] = static_cast<float>(acc);
    }
#endif

    // Prefix sums for exact O(1) variance normalization at each coarse lag
    std::vector<double> prefSum(Lw + 1, 0.0);
    std::vector<double> prefSumSq(Lw + 1, 0.0);
    for (size_t i = 0; i < Lw; ++i) {
        const double v = static_cast<double>(decimW[i]);
        prefSum[i + 1] = prefSum[i] + v;
        prefSumSq[i + 1] = prefSumSq[i] + v * v;
    }

    std::vector<float> nccCoarse(numLags, 0.0f);
    size_t bestCoarseLag = 0;
    float bestCoarseNCC = -1.0f;
    for (size_t lag = 0; lag < numLags; ++lag) {
        const double sw = prefSum[lag + Lt] - prefSum[lag];
        const double ssw = prefSumSq[lag + Lt] - prefSumSq[lag];
        const double varW = std::max(0.0, ssw - (sw * sw) / static_cast<double>(Lt));
        const double denom = normDecimT * std::sqrt(varW);
        const float ncc = (denom > 1e-12) ? static_cast<float>(static_cast<double>(rawCorr[lag]) / denom) : 0.0f;
        nccCoarse[lag] = ncc;
        if (ncc > bestCoarseNCC) {
            bestCoarseNCC = ncc;
            bestCoarseLag = lag;
        }
    }

    const double clampedSr = std::max(8000.0, sampleRate);
    const size_t exclRadius = std::max<size_t>(4, static_cast<size_t>(std::llround(0.005 * clampedSr / 4.0)));
    float secondPeak = 0.0f;
    for (size_t lag = 0; lag < numLags; ++lag) {
        const size_t dist = (lag > bestCoarseLag) ? (lag - bestCoarseLag) : (bestCoarseLag - lag);
        if (dist > exclRadius) {
            secondPeak = std::max(secondPeak, nccCoarse[lag]);
        }
    }
    const float sidelobeRatio = (secondPeak > 1e-6f) ? (bestCoarseNCC / secondPeak) : 999.0f;

    // Full-rate +/-8 sample refinement
    double fullSumT = 0.0;
    for (float v : dT) fullSumT += static_cast<double>(v);
    const float fullMeanT = static_cast<float>(fullSumT / static_cast<double>(templateLen));
    double fullNormSqT = 0.0;
    for (float v : dT) {
        const double c = static_cast<double>(v - fullMeanT);
        fullNormSqT += c * c;
    }
    const float fullNormT = static_cast<float>(std::sqrt(fullNormSqT));
    if (fullNormT <= 1e-9f) {
        return result;
    }

    const int64_t centerLag = static_cast<int64_t>(bestCoarseLag) * 4;
    const int64_t maxFullLag = static_cast<int64_t>(windowLen - templateLen);
    const int64_t loLag = std::max<int64_t>(0, centerLag - 8);
    const int64_t hiLag = std::min<int64_t>(maxFullLag, centerLag + 8);

    int bestFullLag = static_cast<int>(loLag);
    float bestFullNCC = -1.0f;
    for (int64_t lag = loLag; lag <= hiLag; ++lag) {
        const float ncc = computeFullRateNCC(dT, dW, static_cast<size_t>(lag), fullMeanT, fullNormT);
        if (ncc > bestFullNCC) {
            bestFullNCC = ncc;
            bestFullLag = static_cast<int>(lag);
        }
    }

    result.bestLagSamples = bestFullLag;
    result.ncc = bestFullNCC;
    result.sidelobeRatio = sidelobeRatio;
    result.locked = (bestFullNCC >= kSGAutoMixHandoverMinNCC) &&
                    (sidelobeRatio >= kSGAutoMixHandoverMinSidelobeRatio);
    result.fadeDurationSec = result.locked ? kSGAutoMixHandoverMicroFadeSec
                                           : kSGAutoMixHandoverFallbackFadeSec;
    return result;
}
