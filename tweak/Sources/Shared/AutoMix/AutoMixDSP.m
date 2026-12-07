#import "AutoMixDSP.h"
#import "Core/SGLog.h"
#import "Shared/Player/SpeedPitch.h"
#import <AudioToolbox/AudioToolbox.h>
#import <stdatomic.h>
#include <math.h>
#include <string.h>

#define kSGAutoMixMaxFrames 4096
#define kSGAutoMixEchoFrames 144000 // 3.0s at 48 kHz

static atomic_bool sg_dspEnabled;
static atomic_bool sg_dspActive;
static atomic_bool sg_loudnessActive;
static atomic_uint sg_darknessBits;
static atomic_uint sg_bassDipBits;
static atomic_uint sg_echoSendBits;
static atomic_uint sg_beatSecondsBits;

typedef struct {
    atomic_uint_fast64_t rateBits;
    atomic_uint flags, channels, bytes;
} SGAutoMixFormat;
static SGAutoMixFormat sg_hwFormat;

// Pre-allocated static DSP state (render thread only)
static float sg_echoBuf[2][kSGAutoMixEchoFrames];
static uint32_t sg_echoWriteIdx = 0;
static uint32_t sg_echoTailFrames = 0;
static float sg_scratch[2][kSGAutoMixMaxFrames];

typedef struct {
    float b0, b1, b2, a1, a2;
    float z1, z2;
} SGBiquad;

static SGBiquad sg_lpf[2];
static SGBiquad sg_shelf[2];
static float sg_echoHPState[2];
static float sg_echoLPState[2];

static float sg_curDarkness = 0.0f;
static float sg_curBassDip = 0.0f;
static float sg_curEchoSend = 0.0f;
static float sg_lastCoeffDarkness = -1.0f;
static float sg_lastCoeffBassDip = -1.0f;
static double sg_lastCoeffRate = 0.0;

static float sg_outRefRMS = 0.16f;
static float sg_curLoudGain = 1.0f;
static uint32_t sg_idleSampleCounter = 0;

static inline float loadAtomicFloat(atomic_uint *slot) {
    uint32_t bits = atomic_load_explicit(slot, memory_order_relaxed);
    float v;
    memcpy(&v, &bits, sizeof v);
    return v;
}

static inline void storeAtomicFloat(atomic_uint *slot, float v) {
    uint32_t bits;
    memcpy(&bits, &v, sizeof bits);
    atomic_store_explicit(slot, bits, memory_order_relaxed);
}

static inline float readSample(const void *data, UInt32 index, UInt32 bytes, BOOL isFloat, UInt32 fraction) {
    if (bytes == 4) {
        if (isFloat) return ((const float *)data)[index];
        int32_t value = ((const int32_t *)data)[index];
        return fraction ? (float)((double)value / (double)(1u << fraction)) : (float)(value / 2147483648.0);
    }
    return ((const int16_t *)data)[index] / 32768.0f;
}

static inline void writeSample(void *data, UInt32 index, float value, UInt32 bytes, BOOL isFloat, UInt32 fraction) {
    if (bytes == 4 && isFloat) {
        ((float *)data)[index] = value;
        return;
    }
    value = fmaxf(-1.0f, fminf(value, 1.0f));
    if (bytes == 4) {
        double scale = fraction ? (double)(1u << fraction) : 2147483647.0;
        ((int32_t *)data)[index] = (int32_t)(value * scale);
    } else {
        ((int16_t *)data)[index] = (int16_t)(value * 32767.0f);
    }
}

static void updateLowPass(SGBiquad *f, double sr, float cutoffHz) {
    double w0 = 2.0 * M_PI * cutoffHz / sr;
    double cosW0 = cos(w0);
    double alpha = sin(w0) / (2.0 * 0.70710678);
    double a0 = 1.0 + alpha;
    f->b0 = (float)(((1.0 - cosW0) * 0.5) / a0);
    f->b1 = (float)((1.0 - cosW0) / a0);
    f->b2 = f->b0;
    f->a1 = (float)((-2.0 * cosW0) / a0);
    f->a2 = (float)((1.0 - alpha) / a0);
}

static void updateLowShelf(SGBiquad *f, double sr, float freqHz, float gainDB) {
    double A = pow(10.0, gainDB / 40.0);
    double w0 = 2.0 * M_PI * freqHz / sr;
    double cosW0 = cos(w0);
    double sinW0 = sin(w0);
    double alpha = sinW0 / 2.0 * sqrt((A + 1.0 / A) * (1.0 / 0.707 - 1.0) + 2.0);
    double twoSqrtAAlpha = 2.0 * sqrt(A) * alpha;
    double a0 = (A + 1.0) + (A - 1.0) * cosW0 + twoSqrtAAlpha;
    f->b0 = (float)((A * ((A + 1.0) - (A - 1.0) * cosW0 + twoSqrtAAlpha)) / a0);
    f->b1 = (float)((2.0 * A * ((A - 1.0) - (A + 1.0) * cosW0)) / a0);
    f->b2 = (float)((A * ((A + 1.0) - (A - 1.0) * cosW0 - twoSqrtAAlpha)) / a0);
    f->a1 = (float)((-2.0 * ((A - 1.0) + (A + 1.0) * cosW0)) / a0);
    f->a2 = (float)(((A + 1.0) + (A - 1.0) * cosW0 - twoSqrtAAlpha) / a0);
}

static inline float processBiquad(SGBiquad *f, float x) {
    float y = f->b0 * x + f->z1;
    f->z1 = f->b1 * x - f->a1 * y + f->z2;
    f->z2 = f->b2 * x - f->a2 * y;
    return y;
}

static void prepareOutput(AudioUnit unit) {
    AudioStreamBasicDescription fmt = {0};
    UInt32 size = sizeof fmt;
    if (AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &fmt, &size) != noErr ||
        fmt.mFormatID != kAudioFormatLinearPCM || fmt.mSampleRate <= 0) {
        return;
    }
    uint64_t bits;
    memcpy(&bits, &fmt.mSampleRate, sizeof bits);
    atomic_store_explicit(&sg_hwFormat.rateBits, bits, memory_order_relaxed);
    atomic_store_explicit(&sg_hwFormat.flags, fmt.mFormatFlags, memory_order_relaxed);
    atomic_store_explicit(&sg_hwFormat.channels, fmt.mChannelsPerFrame, memory_order_relaxed);
    atomic_store_explicit(&sg_hwFormat.bytes, fmt.mBitsPerChannel / 8, memory_order_relaxed);
}

static OSStatus rendered(void *refCon, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *timestamp,
                         UInt32 bus, UInt32 frames, AudioBufferList *data) {
    if (!(*flags & kAudioUnitRenderAction_PostRender) || bus != 0 || !data || !data->mNumberBuffers || !frames) return noErr;
    if (!atomic_load_explicit(&sg_dspEnabled, memory_order_relaxed)) return noErr;

    AudioUnit unit = (AudioUnit)refCon;
    if (!SGPlayerBeginProcessing(unit)) return noErr;

    uint64_t rateBits = atomic_load_explicit(&sg_hwFormat.rateBits, memory_order_relaxed);
    double sr = 0;
    memcpy(&sr, &rateBits, sizeof sr);
    UInt32 formatFlags = atomic_load_explicit(&sg_hwFormat.flags, memory_order_relaxed);
    UInt32 channels = atomic_load_explicit(&sg_hwFormat.channels, memory_order_relaxed);
    UInt32 bytes = atomic_load_explicit(&sg_hwFormat.bytes, memory_order_relaxed);

    if (sr <= 0 || channels < 1 || channels > 2 || frames > kSGAutoMixMaxFrames || (bytes != 2 && bytes != 4)) {
        SGPlayerEndProcessing();
        return noErr;
    }
    BOOL isFloat = (formatFlags & kAudioFormatFlagIsFloat) != 0;
    BOOL split = (formatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    UInt32 fraction = (formatFlags & kLinearPCMFormatFlagsSampleFractionMask) >> kLinearPCMFormatFlagsSampleFractionShift;
    if (split ? data->mNumberBuffers != channels : (data->mNumberBuffers != 1 || data->mBuffers[0].mNumberChannels != channels)) {
        SGPlayerEndProcessing();
        return noErr;
    }
    for (UInt32 b = 0; b < data->mNumberBuffers; b++) {
        if (!data->mBuffers[b].mData || data->mBuffers[b].mDataByteSize < frames * bytes * (split ? 1 : channels)) {
            SGPlayerEndProcessing();
            return noErr;
        }
    }

    BOOL silent = (*flags & kAudioUnitRenderAction_OutputIsSilence) != 0;
    BOOL active = atomic_load_explicit(&sg_dspActive, memory_order_relaxed);
    float targetDarkness = active ? loadAtomicFloat(&sg_darknessBits) : 0.0f;
    float targetBassDip = active ? loadAtomicFloat(&sg_bassDipBits) : 0.0f;
    float targetEchoSend = active ? loadAtomicFloat(&sg_echoSendBits) : 0.0f;
    float beatSec = loadAtomicFloat(&sg_beatSecondsBits);
    if (beatSec < 0.30f || beatSec > 1.00f) beatSec = 0.50f;
    BOOL loudActive = active && atomic_load_explicit(&sg_loudnessActive, memory_order_relaxed);

    if (!active && sg_echoTailFrames == 0 &&
        sg_curDarkness < 0.002f && sg_curBassDip < 0.002f && fabsf(sg_curLoudGain - 1.0f) < 0.002f) {
        if (!silent) {
            sg_idleSampleCounter += frames;
            if (sg_idleSampleCounter >= (uint32_t)(sr * 0.1)) {
                sg_idleSampleCounter = 0;
                const void *src = data->mBuffers[0].mData;
                double sumSq = 0.0;
                UInt32 step = MAX(1, frames / 64);
                UInt32 n = 0;
                for (UInt32 i = 0; i < frames; i += step) {
                    float s = readSample(src, split ? i : i * channels, bytes, isFloat, fraction);
                    sumSq += (double)s * (double)s;
                    n++;
                }
                if (n > 0) {
                    float rms = sqrtf((float)(sumSq / n) + 1e-10f);
                    if (rms > 0.01f && rms < 0.9f) {
                        sg_outRefRMS = sg_outRefRMS * 0.92f + rms * 0.08f;
                    }
                }
            }
        }
        SGPlayerEndProcessing();
        return noErr;
    }

    float *lanes[2];
    BOOL direct = split && isFloat && bytes == 4 && !silent;
    for (UInt32 c = 0; c < channels; c++) {
        if (direct) {
            lanes[c] = (float *)data->mBuffers[c].mData;
        } else {
            lanes[c] = sg_scratch[c];
            const void *src = data->mBuffers[split ? c : 0].mData;
            for (UInt32 i = 0; i < frames; i++) {
                lanes[c][i] = silent ? 0.0f : readSample(src, split ? i : i * channels + c, bytes, isFloat, fraction);
            }
        }
    }

    float paramSmooth = 1.0f - expf(-(float)frames / (float)(sr * 0.045));
    sg_curDarkness += (targetDarkness - sg_curDarkness) * paramSmooth;
    sg_curBassDip += (targetBassDip - sg_curBassDip) * paramSmooth;
    sg_curEchoSend += (targetEchoSend - sg_curEchoSend) * paramSmooth;

    if (fabsf(sg_curDarkness - sg_lastCoeffDarkness) > 0.005f || sr != sg_lastCoeffRate) {
        float cutoff = 18000.0f * powf(3600.0f / 18000.0f, fmaxf(0.0f, fminf(1.0f, sg_curDarkness)));
        for (UInt32 c = 0; c < channels; c++) updateLowPass(&sg_lpf[c], sr, cutoff);
        sg_lastCoeffDarkness = sg_curDarkness;
    }
    if (fabsf(sg_curBassDip - sg_lastCoeffBassDip) > 0.005f || sr != sg_lastCoeffRate) {
        float gainDB = -4.5f * fmaxf(0.0f, fminf(1.0f, sg_curBassDip));
        for (UInt32 c = 0; c < channels; c++) updateLowShelf(&sg_shelf[c], sr, 140.0f, gainDB);
        sg_lastCoeffBassDip = sg_curBassDip;
    }
    sg_lastCoeffRate = sr;

    float hpAlpha = 1.0f - expf(-2.0f * (float)M_PI * 300.0f / (float)sr);
    float lpAlpha = 1.0f - expf(-2.0f * (float)M_PI * 4000.0f / (float)sr);

    uint32_t d1 = (uint32_t)fmin((double)kSGAutoMixEchoFrames - 2.0, sr * beatSec);
    uint32_t d2 = (uint32_t)fmin((double)kSGAutoMixEchoFrames - 2.0, sr * beatSec * 2.0);
    if (sg_curEchoSend > 0.01f) {
        sg_echoTailFrames = d2 + (uint32_t)(sr * 0.25);
    } else if (sg_echoTailFrames > frames) {
        sg_echoTailFrames -= frames;
    } else {
        sg_echoTailFrames = 0;
    }

    double blockSq = 0.0;
    for (UInt32 c = 0; c < channels; c++) {
        for (UInt32 i = 0; i < frames; i++) {
            float s = lanes[c][i];
            blockSq += (double)s * (double)s;
        }
    }
    float blockRMS = sqrtf((float)(blockSq / (double)(frames * channels)) + 1e-10f);
    float targetLoudGain = 1.0f;
    if (loudActive && blockRMS > 0.008f) {
        float ratio = sg_outRefRMS / blockRMS;
        targetLoudGain = fmaxf(0.708f, fminf(1.585f, ratio));
    }
    float loudSmooth = 1.0f - expf(-(float)frames / (float)(sr * 0.25));
    float startLoudGain = sg_curLoudGain;
    sg_curLoudGain += (targetLoudGain - sg_curLoudGain) * loudSmooth;
    float loudStep = (sg_curLoudGain - startLoudGain) / (float)frames;

    BOOL applyLPF = sg_curDarkness > 0.005f;
    BOOL applyShelf = sg_curBassDip > 0.005f;
    BOOL applyEcho = (sg_curEchoSend > 0.002f || sg_echoTailFrames > 0);

    for (UInt32 i = 0; i < frames; i++) {
        uint32_t wIdx = (sg_echoWriteIdx + i) % kSGAutoMixEchoFrames;
        uint32_t rIdx1 = (wIdx + kSGAutoMixEchoFrames - d1) % kSGAutoMixEchoFrames;
        uint32_t rIdx2 = (wIdx + kSGAutoMixEchoFrames - d2) % kSGAutoMixEchoFrames;
        float g = startLoudGain + loudStep * (float)i;

        for (UInt32 c = 0; c < channels; c++) {
            float x = lanes[c][i];
            float y = x;
            if (applyLPF) y = processBiquad(&sg_lpf[c], y);
            if (applyShelf) y = processBiquad(&sg_shelf[c], y);
            y *= g;

            if (applyEcho) {
                sg_echoHPState[c] += hpAlpha * (x - sg_echoHPState[c]);
                float hp = x - sg_echoHPState[c];
                sg_echoLPState[c] += lpAlpha * (hp - sg_echoLPState[c]);
                sg_echoBuf[c][wIdx] = sg_echoLPState[c] * sg_curEchoSend;

                float wet = sg_echoBuf[c][rIdx1] * 0.22f + sg_echoBuf[c][rIdx2] * 0.11f;
                y += wet;
            }

            if (y > 0.98f) y = 0.98f + 0.02f * tanhf((y - 0.98f) / 0.02f);
            else if (y < -0.98f) y = -0.98f + 0.02f * tanhf((y + 0.98f) / 0.02f);

            lanes[c][i] = y;
        }
    }
    if (applyEcho) {
        sg_echoWriteIdx = (sg_echoWriteIdx + frames) % kSGAutoMixEchoFrames;
    }

    if (!direct) {
        for (UInt32 c = 0; c < channels; c++) {
            void *dst = data->mBuffers[split ? c : 0].mData;
            for (UInt32 i = 0; i < frames; i++) {
                writeSample(dst, split ? i : i * channels + c, lanes[c][i], bytes, isFloat, fraction);
            }
        }
        *flags &= ~kAudioUnitRenderAction_OutputIsSilence;
    }
    SGPlayerEndProcessing();
    return noErr;
}

static void listenTo(AudioUnit unit) {
    static AudioUnit attached;
    if (attached) AudioUnitRemoveRenderNotify(attached, rendered, attached);
    attached = NULL;
    if (!unit || !SGPlayerMusicOutputRunning()) return;
    prepareOutput(unit);
    OSStatus status = AudioUnitAddRenderNotify(unit, rendered, unit);
    if (status != noErr) SGLog(@"automix dsp: render notify failed (%d)", (int)status);
    else attached = unit;
}

void SGAutoMixDSPRegister(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        storeAtomicFloat(&sg_beatSecondsBits, 0.50f);
        BOOL ok = SGPlayerWatchMusicOutput(listenTo);
        SGLog(@"automix dsp: registered music output watcher=%d", ok);
    });
}

void SGAutoMixDSPSetEnabled(BOOL enabled) {
    atomic_store_explicit(&sg_dspEnabled, enabled ? true : false, memory_order_relaxed);
    if (!enabled) SGAutoMixDSPReset();
}

void SGAutoMixDSPUpdate(BOOL active, float darkness, float bassDip, float echoSend, float beatSeconds, BOOL loudnessActive) {
    atomic_store_explicit(&sg_dspActive, active ? true : false, memory_order_relaxed);
    atomic_store_explicit(&sg_loudnessActive, loudnessActive ? true : false, memory_order_relaxed);
    storeAtomicFloat(&sg_darknessBits, fmaxf(0.0f, fminf(1.0f, darkness)));
    storeAtomicFloat(&sg_bassDipBits, fmaxf(0.0f, fminf(1.0f, bassDip)));
    storeAtomicFloat(&sg_echoSendBits, fmaxf(0.0f, fminf(1.0f, echoSend)));
    if (isfinite(beatSeconds) && beatSeconds >= 0.30f && beatSeconds <= 1.00f) {
        storeAtomicFloat(&sg_beatSecondsBits, beatSeconds);
    }
}

void SGAutoMixDSPReset(void) {
    atomic_store_explicit(&sg_dspActive, false, memory_order_relaxed);
    atomic_store_explicit(&sg_loudnessActive, false, memory_order_relaxed);
    storeAtomicFloat(&sg_darknessBits, 0.0f);
    storeAtomicFloat(&sg_bassDipBits, 0.0f);
    storeAtomicFloat(&sg_echoSendBits, 0.0f);
}

NSString *SGAutoMixDSPStatusSummary(void) {
    if (!atomic_load_explicit(&sg_dspEnabled, memory_order_relaxed)) {
        return @"Transition DSP: off";
    }
    BOOL active = atomic_load_explicit(&sg_dspActive, memory_order_relaxed);
    float d = loadAtomicFloat(&sg_darknessBits);
    float b = loadAtomicFloat(&sg_bassDipBits);
    float e = loadAtomicFloat(&sg_echoSendBits);
    if (!active) {
        return @"Transition DSP: armed (EQ + beat echo + loudness)";
    }
    return [NSString stringWithFormat:@"Transition DSP: active (LPF %.0f%% · bass -%.1fdB · echo %.0f%%)",
            d * 100.0f, b * 4.5f, e * 100.0f];
}
