#import "AutoMixEchoOutDSP.h"
#import "Core/SGLog.h"
#import "Shared/Audio/SGAudioPipeline.h"
#import <AudioToolbox/AudioToolbox.h>
#import <stdatomic.h>
#include <math.h>
#include <string.h>

#define kSGEchoMaxFrames 4096
#define kSGEchoRingFrames 144000 // 3.0s at 48 kHz

typedef NS_ENUM(int, SGEchoMode) {
    SGEchoModeIdle = 0,
    SGEchoModeArmed = 1,
    SGEchoModeCapturing = 2,
    SGEchoModeEchoTail = 3,
};

static atomic_int sg_mode = SGEchoModeIdle;
static atomic_uint sg_beatSecBits;
static atomic_uint_fast64_t sg_framesUntilCapture = 0;
static atomic_uint_fast64_t sg_framesUntilSwitch = 0;
static atomic_uint sg_generation = 0;

typedef struct {
    atomic_uint_fast64_t rateBits;
    atomic_uint flags, channels, bytes;
} SGEchoFormat;
static SGEchoFormat sg_hwFormat;

// Pre-allocated static DSP buffers (render thread only, zero heap allocation)
static float sg_echoBuf[2][kSGEchoRingFrames];
static uint32_t sg_writeIdx = 0;
static atomic_uint sg_tailRemainingFrames = 0;
static float sg_hpState[2];
static float sg_lpState[2];
static float sg_scratch[2][kSGEchoMaxFrames];
static uint32_t sg_lastGenSeen = 0;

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

    int mode = atomic_load_explicit(&sg_mode, memory_order_acquire);
    if (mode == SGEchoModeIdle) return noErr;

    uint64_t rateBits = atomic_load_explicit(&sg_hwFormat.rateBits, memory_order_relaxed);
    double sr = 0;
    memcpy(&sr, &rateBits, sizeof sr);
    UInt32 formatFlags = atomic_load_explicit(&sg_hwFormat.flags, memory_order_relaxed);
    UInt32 channels = atomic_load_explicit(&sg_hwFormat.channels, memory_order_relaxed);
    UInt32 bytes = atomic_load_explicit(&sg_hwFormat.bytes, memory_order_relaxed);

    if (sr <= 0 || channels < 1 || channels > 2 || frames > kSGEchoMaxFrames || (bytes != 2 && bytes != 4)) return noErr;
    BOOL isFloat = (formatFlags & kAudioFormatFlagIsFloat) != 0;
    BOOL split = (formatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
    UInt32 fraction = (formatFlags & kLinearPCMFormatFlagsSampleFractionMask) >> kLinearPCMFormatFlagsSampleFractionShift;
    if (split ? data->mNumberBuffers != channels : (data->mNumberBuffers != 1 || data->mBuffers[0].mNumberChannels != channels)) return noErr;
    for (UInt32 b = 0; b < data->mNumberBuffers; b++) {
        if (!data->mBuffers[b].mData || data->mBuffers[b].mDataByteSize < frames * bytes * (split ? 1 : channels)) return noErr;
    }

    uint32_t gen = atomic_load_explicit(&sg_generation, memory_order_relaxed);
    if (gen != sg_lastGenSeen) {
        sg_lastGenSeen = gen;
        memset(sg_echoBuf, 0, sizeof(sg_echoBuf));
        memset(sg_hpState, 0, sizeof(sg_hpState));
        memset(sg_lpState, 0, sizeof(sg_lpState));
        sg_writeIdx = 0;
        atomic_store_explicit(&sg_tailRemainingFrames, 0, memory_order_relaxed);
    }

    // Sample-accurate countdown on the audio thread (zero NSTimer jitter)
    if (mode == SGEchoModeArmed) {
        uint64_t untilCap = atomic_load_explicit(&sg_framesUntilCapture, memory_order_relaxed);
        uint64_t untilSw = atomic_load_explicit(&sg_framesUntilSwitch, memory_order_relaxed);
        untilCap = (untilCap > frames) ? (untilCap - frames) : 0;
        untilSw = (untilSw > frames) ? (untilSw - frames) : 0;
        atomic_store_explicit(&sg_framesUntilCapture, untilCap, memory_order_relaxed);
        atomic_store_explicit(&sg_framesUntilSwitch, untilSw, memory_order_relaxed);
        if (untilCap == 0) {
            mode = SGEchoModeCapturing;
            atomic_store_explicit(&sg_mode, mode, memory_order_release);
        } else {
            return noErr;
        }
    } else if (mode == SGEchoModeCapturing) {
        uint64_t untilSw = atomic_load_explicit(&sg_framesUntilSwitch, memory_order_relaxed);
        untilSw = (untilSw > frames) ? (untilSw - frames) : 0;
        atomic_store_explicit(&sg_framesUntilSwitch, untilSw, memory_order_relaxed);
        if (untilSw == 0) {
            mode = SGEchoModeEchoTail;
            atomic_store_explicit(&sg_tailRemainingFrames, (uint32_t)(sr * 2.4), memory_order_relaxed);
            atomic_store_explicit(&sg_mode, mode, memory_order_release);
        }
    }

    BOOL silent = (*flags & kAudioUnitRenderAction_OutputIsSilence) != 0;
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

    float beatSec = loadAtomicFloat(&sg_beatSecBits);
    if (beatSec < 0.30f || beatSec > 1.00f) beatSec = 0.50f;
    // 1/2-beat ping-pong stereo delay
    uint32_t halfBeatFrames = (uint32_t)fmax(1.0, fmin((double)kSGEchoRingFrames - 4.0, sr * beatSec * 0.5));
    float hpAlpha = 1.0f - expf(-2.0f * (float)M_PI * 300.0f / (float)sr);
    float lpAlpha = 1.0f - expf(-2.0f * (float)M_PI * 4000.0f / (float)sr);
    const float feedback = 0.52f;
    const float wetLevel = 0.38f;
    BOOL capturing = (mode == SGEchoModeCapturing);

    for (UInt32 i = 0; i < frames; i++) {
        uint32_t wIdx = (sg_writeIdx + i) % kSGEchoRingFrames;
        uint32_t rIdx = (wIdx + kSGEchoRingFrames - halfBeatFrames) % kSGEchoRingFrames;

        float fbL = sg_echoBuf[1][rIdx] * feedback; // ping-pong cross-channel feedback
        float fbR = sg_echoBuf[0][rIdx] * feedback;

        for (UInt32 c = 0; c < channels; c++) {
            float dry = lanes[c][i];
            float send = 0.0f;
            if (capturing) {
                sg_hpState[c] += hpAlpha * (dry - sg_hpState[c]);
                float hp = dry - sg_hpState[c];
                sg_lpState[c] += lpAlpha * (hp - sg_lpState[c]);
                send = sg_lpState[c];
            }
            float fb = (c == 0) ? fbL : fbR;
            sg_echoBuf[c][wIdx] = send + fb;

            if (!capturing) {
                // Track B enters 100% dry and unfiltered; only Track A's decaying echo tail is summed underneath
                float wet = sg_echoBuf[c][rIdx] * wetLevel;
                float out = dry + wet;
                if (out > 0.98f) out = 0.98f + 0.02f * tanhf((out - 0.98f) / 0.02f);
                else if (out < -0.98f) out = -0.98f + 0.02f * tanhf((out + 0.98f) / 0.02f);
                lanes[c][i] = out;
            }
        }
    }
    sg_writeIdx = (sg_writeIdx + frames) % kSGEchoRingFrames;

    if (!capturing) {
        uint32_t rem = atomic_load_explicit(&sg_tailRemainingFrames, memory_order_relaxed);
        rem = (rem > frames) ? (rem - frames) : 0;
        atomic_store_explicit(&sg_tailRemainingFrames, rem, memory_order_relaxed);
        if (rem == 0) {
            atomic_store_explicit(&sg_mode, SGEchoModeIdle, memory_order_release);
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
    }
    return noErr;
}

void SGAutoMixEchoOutDSPRegister(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        storeAtomicFloat(&sg_beatSecBits, 0.50f);
        static const SGAudioProcessor processor = {prepareOutput, rendered};
        BOOL ok = SGAudioPipelineRegister(SGAudioStageAutoMix, &processor);
        SGLog(@"automix echo-out: registered SGAudioStageAutoMix=%d", ok);
    });
}

void SGAutoMixEchoOutDSPArm(double secondsUntilEnd, double beatSeconds) {
    if (!isfinite(secondsUntilEnd) || secondsUntilEnd <= 0.5) return;
    double beat = (isfinite(beatSeconds) && beatSeconds >= 0.30 && beatSeconds <= 1.00) ? beatSeconds : 0.50;
    storeAtomicFloat(&sg_beatSecBits, (float)beat);

    uint64_t rateBits = atomic_load_explicit(&sg_hwFormat.rateBits, memory_order_relaxed);
    double sr = 0;
    memcpy(&sr, &rateBits, sizeof sr);
    if (sr <= 0) sr = 44100.0;

    double captureLead = beat * 2.0;
    double waitSecs = fmax(0.0, secondsUntilEnd - captureLead);
    atomic_store_explicit(&sg_framesUntilCapture, (uint64_t)(waitSecs * sr), memory_order_relaxed);
    atomic_store_explicit(&sg_framesUntilSwitch, (uint64_t)(secondsUntilEnd * sr), memory_order_relaxed);
    atomic_fetch_add_explicit(&sg_generation, 1, memory_order_relaxed);
    atomic_store_explicit(&sg_mode, waitSecs <= 0.05 ? SGEchoModeCapturing : SGEchoModeArmed, memory_order_release);
}

void SGAutoMixEchoOutDSPOnTrackSwitch(void) {
    int mode = atomic_load_explicit(&sg_mode, memory_order_acquire);
    if (mode == SGEchoModeCapturing) {
        uint64_t rateBits = atomic_load_explicit(&sg_hwFormat.rateBits, memory_order_relaxed);
        double sr = 0;
        memcpy(&sr, &rateBits, sizeof sr);
        if (sr <= 0) sr = 44100.0;
        atomic_store_explicit(&sg_tailRemainingFrames, (uint32_t)(sr * 2.4), memory_order_relaxed);
        atomic_store_explicit(&sg_mode, SGEchoModeEchoTail, memory_order_release);
    } else if (mode == SGEchoModeArmed) {
        atomic_store_explicit(&sg_mode, SGEchoModeIdle, memory_order_release);
    }
}

void SGAutoMixEchoOutDSPDisarm(void) {
    atomic_store_explicit(&sg_mode, SGEchoModeIdle, memory_order_release);
}

NSString *SGAutoMixEchoOutDSPStatus(void) {
    int mode = atomic_load_explicit(&sg_mode, memory_order_acquire);
    switch (mode) {
        case SGEchoModeArmed: return @"Tier 3B Echo-Out: armed (dry bus)";
        case SGEchoModeCapturing: return @"Tier 3B Echo-Out: capturing 2-beat tap";
        case SGEchoModeEchoTail: return @"Tier 3B Echo-Out: decaying tail under dry Track B";
        default: return @"Tier 3B Echo-Out: idle";
    }
}
