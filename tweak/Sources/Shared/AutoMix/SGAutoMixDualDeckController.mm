#import "SGAutoMixDualDeckController.h"
#import "SGAutoMixDualDeck.h"
#import "SGAutoMixHandover.h"
#import "SGAutoMixLocalAnalyzer.h"
#import "AutoMixPlayerBridge.h"
#import "AutoMixTelemetry.h"
#import "SGTransitionFactsInternal.h"
#import "Shared/Audio/SGAudioPipeline.h"
#import "Shared/Audio/SGAudioRingBuffer.h"
#import "Shared/Sing/Sing.h"
#import "Core/SGLog.h"

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <os/lock.h>
#include <atomic>
#include <cmath>
#include <cstring>
#include <vector>

namespace {

static constexpr uint32_t kRingPackets = 128;
static constexpr uint32_t kRingMaxFrames = 512;
static constexpr uint32_t kRingChannels = 2;
static constexpr size_t kRenderScratchFrames = 4096;

enum class DualDeckPhase : int {
    Idle = 0,
    Armed,
    EntryFade,
    Blending,
    HandoverCoast,
    HandoverFade,
    Aborting
};

struct DecodedTrackSource {
    ExtAudioFileRef file = nullptr;
    double sampleRate = 48000.0;
    int64_t totalFrames = 0;
    int64_t cursorFrame = 0;
    std::vector<float> interleaveScratch;

    void close() {
        if (file) {
            ExtAudioFileDispose(file);
            file = nullptr;
        }
        totalFrames = 0;
        cursorFrame = 0;
    }

    bool open(NSString *path, double targetSampleRate) {
        close();
        if (!path.length) return false;
        NSURL *url = [NSURL fileURLWithPath:path];
        if (!url) return false;

        OSStatus st = ExtAudioFileOpenURL((__bridge CFURLRef)url, &file);
        if (st != noErr || !file) {
            file = nullptr;
            return false;
        }

        AudioStreamBasicDescription fileFmt{};
        UInt32 propSize = sizeof(fileFmt);
        st = ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &propSize, &fileFmt);
        if (st != noErr || fileFmt.mSampleRate <= 0.0) {
            close();
            return false;
        }

        SInt64 fileFrames = 0;
        propSize = sizeof(fileFrames);
        ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileLengthFrames, &propSize, &fileFrames);

        sampleRate = targetSampleRate;
        AudioStreamBasicDescription clientFmt{};
        clientFmt.mSampleRate = sampleRate;
        clientFmt.mFormatID = kAudioFormatLinearPCM;
        clientFmt.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
        clientFmt.mBitsPerChannel = 32;
        clientFmt.mChannelsPerFrame = 2;
        clientFmt.mFramesPerPacket = 1;
        clientFmt.mBytesPerFrame = sizeof(float) * 2;
        clientFmt.mBytesPerPacket = clientFmt.mBytesPerFrame;

        st = ExtAudioFileSetProperty(file, kExtAudioFileProperty_ClientDataFormat, sizeof(clientFmt), &clientFmt);
        if (st != noErr) {
            close();
            return false;
        }

        totalFrames = static_cast<int64_t>(std::llround(static_cast<double>(fileFrames) * (sampleRate / fileFmt.mSampleRate)));
        cursorFrame = -1;
        interleaveScratch.resize(kRenderScratchFrames * 2, 0.0f);
        return true;
    }

    void readFrames(int64_t startFrame, float *outL, float *outR, size_t frames) {
        std::fill_n(outL, frames, 0.0f);
        std::fill_n(outR, frames, 0.0f);
        if (!file || frames == 0) return;

        int64_t srcStart = startFrame;
        size_t dstOffset = 0;
        size_t remaining = frames;
        if (srcStart < 0) {
            const size_t zeroCount = static_cast<size_t>(std::min<int64_t>(-srcStart, static_cast<int64_t>(remaining)));
            dstOffset += zeroCount;
            remaining -= zeroCount;
            srcStart = 0;
        }
        if (remaining == 0 || srcStart >= totalFrames) return;

        if (cursorFrame != srcStart) {
            if (ExtAudioFileSeek(file, srcStart) != noErr) return;
            cursorFrame = srcStart;
        }

        if (interleaveScratch.size() < remaining * 2) {
            interleaveScratch.resize(remaining * 2, 0.0f);
        }

        UInt32 ioFrames = static_cast<UInt32>(remaining);
        AudioBufferList abl{};
        abl.mNumberBuffers = 1;
        abl.mBuffers[0].mNumberChannels = 2;
        abl.mBuffers[0].mDataByteSize = ioFrames * 2 * sizeof(float);
        abl.mBuffers[0].mData = interleaveScratch.data();

        if (ExtAudioFileRead(file, &ioFrames, &abl) == noErr && ioFrames > 0) {
            cursorFrame += ioFrames;
            for (UInt32 i = 0; i < ioFrames; ++i) {
                outL[dstOffset + i] = interleaveScratch[i * 2];
                outR[dstOffset + i] = interleaveScratch[i * 2 + 1];
            }
        }
    }
};

static void readDecodedCallback(void *ctx, int64_t startFrame, float *outL, float *outR, size_t frames) {
    static_cast<DecodedTrackSource *>(ctx)->readFrames(startFrame, outL, outR, frames);
}

struct DualDeckContext {
    std::atomic<int> phase{static_cast<int>(DualDeckPhase::Idle)};
    std::atomic<uint64_t> generation{1};
    std::atomic<bool> producerStop{false};
    std::atomic<bool> localTrackA{false};
    std::atomic<bool> localTrackB{false};
    std::atomic<bool> handoverSkipRequested{false};
    std::atomic<bool> handoverSkipDispatched{false};
    std::atomic<bool> handoverMatchReady{false};
    std::atomic<bool> handoverMatchLocked{false};
    std::atomic<bool> flushRingsRequested{false};
    std::atomic<int64_t> framesUntilMix{0};
    std::atomic<double> outStartSec{0.0};

    SGAutoMixAbortState abortState;
    SGAutoMixDualDeckEngine engine;

    SGAudioRingBuffer *deckARing = nullptr;
    SGAudioRingBuffer *deckBRing = nullptr;

    double sampleRate = 48000.0;
    double stretchRateA = 1.0;
    double stretchRateB = 1.0;
    size_t entryFadeSamples = 240;
    size_t entryFadeElapsed = 0;
    size_t blendTotalSamples = 48000 * 6;
    size_t blendElapsedSamples = 0;
    size_t coastSamples = 0;
    size_t maxCoastSamples = 48000 * 450 / 1000;
    size_t handoverFadeSamples = 480;
    size_t handoverFadeElapsed = 0;
    double handoverSeekTargetSec = 0.0;

    // Pre-allocated render-thread scratch (zero alloc in AURemoteIO)
    float scratchAL[kRenderScratchFrames]{};
    float scratchAR[kRenderScratchFrames]{};
    float scratchBL[kRenderScratchFrames]{};
    float scratchBR[kRenderScratchFrames]{};
    float scratchMixL[kRenderScratchFrames]{};
    float scratchMixR[kRenderScratchFrames]{};
    float scratchNativeL[kRenderScratchFrames]{};
    float scratchNativeR[kRenderScratchFrames]{};
    float ringInterleaved[kRingMaxFrames * 2]{};

    // Pre-allocated handover capture buffers (600 ms native + 100 ms template @ up to 96 kHz)
    static constexpr size_t kMaxWindowCap = 60000;
    static constexpr size_t kMaxTemplateCap = 12000;
    float handoverWindowMono[kMaxWindowCap]{};
    float handoverTemplateMono[kMaxTemplateCap]{};
    size_t handoverWindowCap = 28800;
    size_t handoverTemplateCap = 4800;
    size_t handoverWindowWrite = 0;
    size_t handoverTemplateWrite = 0;
    std::atomic<bool> handoverBuffersCaptured{false};
};

static DualDeckContext g_ctx;
static dispatch_queue_t g_producerQueue;
static BOOL g_observersInstalled = NO;

static os_unfair_lock g_windowLock = OS_UNFAIR_LOCK_INIT;
static NSString *g_windowFromURI;
static NSString *g_windowToURI;
static double g_windowOutStart = 0.0;
static double g_windowOutEnd = 0.0;
static double g_windowInStart = 0.0;
static double g_windowInEnd = 0.0;
static bool g_windowValid = false;

static void notifyVisualRefreshAsync(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        SGAutoMixRefreshTransition();
    });
}

static void setWindowMetadata(NSString *fromURI, NSString *toURI, double outStart, double outEnd, double inStart, double inEnd) {
    os_unfair_lock_lock(&g_windowLock);
    g_windowFromURI = [fromURI copy];
    g_windowToURI = [toURI copy];
    g_windowOutStart = outStart;
    g_windowOutEnd = outEnd;
    g_windowInStart = inStart;
    g_windowInEnd = inEnd;
    g_windowValid = (fromURI.length > 0 && toURI.length > 0 && outEnd > outStart);
    os_unfair_lock_unlock(&g_windowLock);
    notifyVisualRefreshAsync();
}

static void clearWindowMetadata(void) {
    os_unfair_lock_lock(&g_windowLock);
    bool wasValid = g_windowValid;
    g_windowFromURI = nil;
    g_windowToURI = nil;
    g_windowOutStart = 0.0;
    g_windowOutEnd = 0.0;
    g_windowInStart = 0.0;
    g_windowInEnd = 0.0;
    g_windowValid = false;
    os_unfair_lock_unlock(&g_windowLock);
    if (wasValid) notifyVisualRefreshAsync();
}

static double queryLiveBusSampleRate(void) {
    AudioStreamBasicDescription fmt{};
    if (SGAudioPipelineSourceFormat(&fmt) && fmt.mSampleRate >= 8000.0) {
        return fmt.mSampleRate;
    }
    double avRate = [AVAudioSession sharedInstance].sampleRate;
    return (avRate >= 8000.0) ? avRate : 48000.0;
}

static NSString *mirCacheFilePath(void) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    NSURL *dir = [caches URLByAppendingPathComponent:@"spoti.pw/AutoMix" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir URLByAppendingPathComponent:@"mir-cache.json"].path;
}

static NSMutableDictionary *loadMIRCache(void) {
    NSData *data = [NSData dataWithContentsOfFile:mirCacheFilePath()];
    if (!data) return [NSMutableDictionary dictionary];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    return [obj isKindOfClass:NSDictionary.class] ? [obj mutableCopy] : [NSMutableDictionary dictionary];
}

static void saveMIRCache(NSDictionary *cache) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:cache options:0 error:nil];
    if (data) [data writeToFile:mirCacheFilePath() atomically:YES];
}

static NSString *mirCacheKey(NSString *uri, NSString *path) {
    NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
    long long mtime = (long long)llround([attrs[NSFileModificationDate] timeIntervalSince1970]);
    return [NSString stringWithFormat:@"%@|%llu|%lld", uri ?: @"", size, mtime];
}

static void analyzeTrackCached(NSString *uri, NSString *path, double *outBPM, double *outOutroCueSec, double *outIntroCueSec) {
    if (!path.length) return;
    NSString *key = mirCacheKey(uri, path);
    NSMutableDictionary *cache = loadMIRCache();
    NSDictionary *hit = [cache[key] isKindOfClass:NSDictionary.class] ? cache[key] : nil;
    if (hit) {
        if (outBPM) *outBPM = [hit[@"bpm"] doubleValue];
        if (outOutroCueSec) *outOutroCueSec = [hit[@"outroCue"] doubleValue];
        if (outIntroCueSec) *outIntroCueSec = [hit[@"introCue"] doubleValue];
        return;
    }

    SGAutoMixLocalAnalysis analysis{};
    if ([SGAutoMixLocalAnalyzer analyzeFileURL:[NSURL fileURLWithPath:path] referenceBPM:0.0 result:&analysis] && analysis.valid) {
        if (outBPM) *outBPM = analysis.bpm;
        if (outOutroCueSec) *outOutroCueSec = analysis.recommendedMixOutSeconds;
        if (outIntroCueSec) *outIntroCueSec = analysis.recommendedMixInSeconds;
        cache[key] = @{
            @"bpm": @(analysis.bpm),
            @"outroCue": @(analysis.recommendedMixOutSeconds),
            @"introCue": @(analysis.recommendedMixInSeconds)
        };
        saveMIRCache(cache);
    }
}

static bool popRingStereo(SGAudioRingBuffer *ring, uint64_t gen, float *outL, float *outR, size_t frames) {
    if (!ring || frames == 0) return false;
    size_t done = 0;
    while (done < frames) {
        SGAudioStamp stamp{};
        if (!SGAudioRingRead(ring, &stamp, g_ctx.ringInterleaved)) {
            std::fill_n(outL + done, frames - done, 0.0f);
            std::fill_n(outR + done, frames - done, 0.0f);
            return done > 0;
        }
        if (stamp.generation != gen) continue;
        const size_t copyCount = std::min<size_t>(stamp.frames, frames - done);
        for (size_t i = 0; i < copyCount; ++i) {
            outL[done + i] = g_ctx.ringInterleaved[i * 2];
            outR[done + i] = g_ctx.ringInterleaved[i * 2 + 1];
        }
        done += copyCount;
    }
    return true;
}

static void drainRing(SGAudioRingBuffer *ring) {
    if (!ring) return;
    SGAudioStamp stamp{};
    while (SGAudioRingRead(ring, &stamp, g_ctx.ringInterleaved)) {}
}

static bool sg_dualDeckPrePull(UInt32 frames, AudioBufferList *data, OSStatus *status) {
    int phaseInt = g_ctx.phase.load(std::memory_order_acquire);
    if (phaseInt == static_cast<int>(DualDeckPhase::Idle) ||
        !data || data->mNumberBuffers < 2 || frames == 0) {
        return false; // 100% bit-exact passthrough
    }

    if (phaseInt == static_cast<int>(DualDeckPhase::Armed)) {
        const int64_t rem = g_ctx.framesUntilMix.fetch_sub(static_cast<int64_t>(frames), std::memory_order_acq_rel) - static_cast<int64_t>(frames);
        if (rem > 0) {
            return false; // 100% bit-exact passthrough until outStartSec
        }
        int expected = static_cast<int>(DualDeckPhase::Armed);
        const int nextPhase = static_cast<int>(g_ctx.localTrackA.load(std::memory_order_relaxed)
                                               ? DualDeckPhase::EntryFade
                                               : DualDeckPhase::Blending);
        if (!g_ctx.phase.compare_exchange_strong(expected, nextPhase, std::memory_order_acq_rel)) {
            return false;
        }
        phaseInt = nextPhase;
    }

    const size_t n = std::min<size_t>(frames, kRenderScratchFrames);
    float *outL = static_cast<float *>(data->mBuffers[0].mData);
    float *outR = static_cast<float *>(data->mBuffers[1].mData);
    if (!outL || !outR) return false;

    // Drain Spotify's native PCM into scratchNative so Spotify's internal clock never stalls.
    AudioBufferList nativeABL{};
    nativeABL.mNumberBuffers = 2;
    nativeABL.mBuffers[0] = {1, static_cast<UInt32>(n * sizeof(float)), g_ctx.scratchNativeL};
    nativeABL.mBuffers[1] = {1, static_cast<UInt32>(n * sizeof(float)), g_ctx.scratchNativeR};
    OSStatus underStatus = SGAudioPipelinePullUnderlying(static_cast<UInt32>(n), &nativeABL, nullptr);
    if (status) *status = underStatus;
    if (underStatus != noErr) {
        return true;
    }

    bool shouldFlush = false;
    const bool aborting = g_ctx.abortState.checkOrStartAbort(&shouldFlush);
    if (shouldFlush) {
        drainRing(g_ctx.deckARing);
        drainRing(g_ctx.deckBRing);
        g_ctx.flushRingsRequested.store(true, std::memory_order_release);
        g_ctx.phase.store(static_cast<int>(DualDeckPhase::Idle), std::memory_order_release);
        std::memcpy(outL, g_ctx.scratchNativeL, n * sizeof(float));
        std::memcpy(outR, g_ctx.scratchNativeR, n * sizeof(float));
        return true;
    }

    const uint64_t gen = g_ctx.generation.load(std::memory_order_relaxed);
    const DualDeckPhase phase = static_cast<DualDeckPhase>(phaseInt);

    if (phase == DualDeckPhase::EntryFade || phase == DualDeckPhase::Blending) {
        if (g_ctx.localTrackA.load(std::memory_order_relaxed)) {
            popRingStereo(g_ctx.deckARing, gen, g_ctx.scratchAL, g_ctx.scratchAR, n);
        } else {
            // Streamed Track A Tail-Capture: 0-latency direct feed from native stream
            std::memcpy(g_ctx.scratchAL, g_ctx.scratchNativeL, n * sizeof(float));
            std::memcpy(g_ctx.scratchAR, g_ctx.scratchNativeR, n * sizeof(float));
        }

        if (phase == DualDeckPhase::EntryFade) {
            for (size_t i = 0; i < n; ++i) {
                const float p = std::min(1.0f, static_cast<float>(g_ctx.entryFadeElapsed) / static_cast<float>(g_ctx.entryFadeSamples));
                float gNative = 1.0f, gRing = 0.0f;
                SGAutoMixCosineFadeGains(p, &gNative, &gRing);
                g_ctx.scratchMixL[i] = gNative * g_ctx.scratchNativeL[i] + gRing * g_ctx.scratchAL[i];
                g_ctx.scratchMixR[i] = gNative * g_ctx.scratchNativeR[i] + gRing * g_ctx.scratchAR[i];
                if (g_ctx.entryFadeElapsed < g_ctx.entryFadeSamples) ++g_ctx.entryFadeElapsed;
            }
            if (g_ctx.entryFadeElapsed >= g_ctx.entryFadeSamples) {
                g_ctx.phase.store(static_cast<int>(DualDeckPhase::Blending), std::memory_order_release);
            }
        } else {
            popRingStereo(g_ctx.deckBRing, gen, g_ctx.scratchBL, g_ctx.scratchBR, n);
            const float p = std::min(1.0f, static_cast<float>(g_ctx.blendElapsedSamples) / static_cast<float>(g_ctx.blendTotalSamples));
            SGAutoMixDeckGains gains{1.0f - p, 1.0f - p, 1.0f - p, p, p, p};
            if (p >= 0.45f && !g_ctx.engine.isBassSwapActive() && !g_ctx.engine.isBassSwapComplete()) {
                g_ctx.engine.triggerBassSwap(0.042);
            }
            g_ctx.engine.renderBlock(g_ctx.scratchAL, g_ctx.scratchAR,
                                     g_ctx.scratchBL, g_ctx.scratchBR,
                                     g_ctx.scratchMixL, g_ctx.scratchMixR,
                                     n, gains, true);
            g_ctx.blendElapsedSamples += n;
            if (g_ctx.blendElapsedSamples >= g_ctx.blendTotalSamples) {
                if (g_ctx.localTrackB.load(std::memory_order_relaxed)) {
                    g_ctx.coastSamples = 0;
                    g_ctx.handoverWindowWrite = 0;
                    g_ctx.handoverTemplateWrite = 0;
                    g_ctx.handoverBuffersCaptured.store(false, std::memory_order_release);
                    g_ctx.handoverSkipRequested.store(true, std::memory_order_release);
                    g_ctx.phase.store(static_cast<int>(DualDeckPhase::HandoverCoast), std::memory_order_release);
                } else {
                    g_ctx.abortState.clearBlend();
                    g_ctx.phase.store(static_cast<int>(DualDeckPhase::Idle), std::memory_order_release);
                }
            }
        }
    } else if (phase == DualDeckPhase::HandoverCoast || phase == DualDeckPhase::HandoverFade) {
        popRingStereo(g_ctx.deckBRing, gen, g_ctx.scratchBL, g_ctx.scratchBR, n);
        std::memcpy(g_ctx.scratchMixL, g_ctx.scratchBL, n * sizeof(float));
        std::memcpy(g_ctx.scratchMixR, g_ctx.scratchBR, n * sizeof(float));

        if (phase == DualDeckPhase::HandoverCoast) {
            for (size_t i = 0; i < n; ++i) {
                if (g_ctx.handoverTemplateWrite < g_ctx.handoverTemplateCap) {
                    g_ctx.handoverTemplateMono[g_ctx.handoverTemplateWrite++] = 0.5f * (g_ctx.scratchBL[i] + g_ctx.scratchBR[i]);
                }
                if (g_ctx.handoverWindowWrite < g_ctx.handoverWindowCap) {
                    g_ctx.handoverWindowMono[g_ctx.handoverWindowWrite++] = 0.5f * (g_ctx.scratchNativeL[i] + g_ctx.scratchNativeR[i]);
                }
            }
            if (g_ctx.handoverWindowWrite >= g_ctx.handoverWindowCap &&
                g_ctx.handoverTemplateWrite >= g_ctx.handoverTemplateCap) {
                g_ctx.handoverBuffersCaptured.store(true, std::memory_order_release);
            }

            g_ctx.coastSamples += n;
            if (g_ctx.handoverMatchReady.load(std::memory_order_acquire) ||
                g_ctx.coastSamples >= g_ctx.maxCoastSamples) {
                const bool locked = g_ctx.handoverMatchLocked.load(std::memory_order_acquire);
                const double fadeSec = locked ? kSGAutoMixHandoverMicroFadeSec : kSGAutoMixHandoverFallbackFadeSec;
                g_ctx.handoverFadeSamples = std::max<size_t>(1, static_cast<size_t>(std::llround(fadeSec * g_ctx.sampleRate)));
                g_ctx.handoverFadeElapsed = 0;
                g_ctx.phase.store(static_cast<int>(DualDeckPhase::HandoverFade), std::memory_order_release);
            }
        } else {
            const bool locked = g_ctx.handoverMatchLocked.load(std::memory_order_acquire);
            for (size_t i = 0; i < n; ++i) {
                const float p = std::min(1.0f, static_cast<float>(g_ctx.handoverFadeElapsed) / static_cast<float>(g_ctx.handoverFadeSamples));
                float gRing = 1.0f, gNative = 0.0f;
                if (locked) {
                    SGAutoMixCosineFadeGains(p, &gRing, &gNative);
                } else {
                    SGAutoMixEqualPowerFadeGains(p, &gRing, &gNative);
                }
                g_ctx.scratchMixL[i] = gRing * g_ctx.scratchBL[i] + gNative * g_ctx.scratchNativeL[i];
                g_ctx.scratchMixR[i] = gRing * g_ctx.scratchBR[i] + gNative * g_ctx.scratchNativeR[i];
                if (g_ctx.handoverFadeElapsed < g_ctx.handoverFadeSamples) ++g_ctx.handoverFadeElapsed;
            }
            if (g_ctx.handoverFadeElapsed >= g_ctx.handoverFadeSamples) {
                g_ctx.abortState.clearBlend();
                g_ctx.phase.store(static_cast<int>(DualDeckPhase::Idle), std::memory_order_release);
            }
        }
    }

    if (aborting) {
        for (size_t i = 0; i < n; ++i) {
            const float mixFactor = g_ctx.abortState.nextAbortMixFactor();
            outL[i] = mixFactor * g_ctx.scratchMixL[i] + (1.0f - mixFactor) * g_ctx.scratchNativeL[i];
            outR[i] = mixFactor * g_ctx.scratchMixR[i] + (1.0f - mixFactor) * g_ctx.scratchNativeR[i];
        }
    } else {
        std::memcpy(outL, g_ctx.scratchMixL, n * sizeof(float));
        std::memcpy(outR, g_ctx.scratchMixR, n * sizeof(float));
    }

    return true;
}

} // namespace

void SGAutoMixDualDeckSetupObservers(void) {
    if (g_observersInstalled) return;
    g_observersInstalled = YES;
    dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0);
    g_producerQueue = dispatch_queue_create("pw.spoti.automix.dualdeck.producer", attr);

    g_ctx.deckARing = SGAudioRingCreate(kRingPackets, kRingMaxFrames, kRingChannels);
    g_ctx.deckBRing = SGAudioRingCreate(kRingPackets, kRingMaxFrames, kRingChannels);
    SGAudioPipelineSetPrePullProcessor(sg_dualDeckPrePull);

    [NSNotificationCenter.defaultCenter addObserverForName:AVAudioSessionRouteChangeNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(__unused NSNotification *note) {
        SGAutoMixDualDeckAbortNow();
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:SGSingChangedNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(__unused NSNotification *note) {
        if (SGAutoMixSingIsOn()) {
            SGAutoMixDualDeckAbortNow();
        }
    }];
}

void SGAutoMixDualDeckArm(NSString *fromURI,
                          NSString *fromPath,
                          double fromDuration,
                          double fromPos,
                          NSString *toURI,
                          NSString *toPath,
                          double blendSeconds) {
    SGAutoMixDualDeckSetupObservers();
    if (!toPath.length || fromDuration <= 0.0 || blendSeconds <= 0.0) return;

    const NSTimeInterval armUptime = NSProcessInfo.processInfo.systemUptime;
    g_ctx.producerStop.store(true, std::memory_order_release);
    const uint64_t gen = g_ctx.generation.fetch_add(1, std::memory_order_acq_rel) + 1;
    const uint64_t ep = g_ctx.abortState.bumpEpoch();

    NSString *fURI = [fromURI copy];
    NSString *fPath = [fromPath copy];
    NSString *tURI = [toURI copy];
    NSString *tPath = [toPath copy];

    dispatch_async(g_producerQueue, ^{
        if (gen != g_ctx.generation.load(std::memory_order_acquire)) return;
        g_ctx.producerStop.store(false, std::memory_order_release);
        drainRing(g_ctx.deckARing);
        drainRing(g_ctx.deckBRing);

        const double sr = queryLiveBusSampleRate();
        g_ctx.sampleRate = sr;
        g_ctx.engine.configure(sr, kRingMaxFrames);
        g_ctx.entryFadeSamples = std::max<size_t>(1, static_cast<size_t>(std::llround(0.005 * sr)));
        g_ctx.entryFadeElapsed = 0;
        g_ctx.blendTotalSamples = std::max<size_t>(1, static_cast<size_t>(std::llround(blendSeconds * sr)));
        g_ctx.blendElapsedSamples = 0;
        g_ctx.maxCoastSamples = std::max<size_t>(1, static_cast<size_t>(std::llround(kSGAutoMixHandoverMaxCoastSec * sr)));
        g_ctx.handoverWindowCap = std::min<size_t>(DualDeckContext::kMaxWindowCap, static_cast<size_t>(std::llround(0.600 * sr)));
        g_ctx.handoverTemplateCap = std::min<size_t>(DualDeckContext::kMaxTemplateCap, static_cast<size_t>(std::llround(0.100 * sr)));
        g_ctx.handoverSkipRequested.store(false, std::memory_order_release);
        g_ctx.handoverSkipDispatched.store(false, std::memory_order_release);
        g_ctx.handoverMatchReady.store(false, std::memory_order_release);
        g_ctx.handoverMatchLocked.store(false, std::memory_order_release);

        double bpmA = 120.0, outroCueA = std::max(0.0, fromDuration - blendSeconds);
        double bpmB = 120.0, introCueB = 0.0;
        if (fPath.length) analyzeTrackCached(fURI, fPath, &bpmA, &outroCueA, nullptr);
        analyzeTrackCached(tURI, tPath, &bpmB, nullptr, &introCueB);

        const double ratio = (bpmA > 20.0 && bpmB > 20.0) ? std::min(1.08, std::max(0.92, bpmA / bpmB)) : 1.0;
        g_ctx.stretchRateA = 1.0;
        g_ctx.stretchRateB = ratio;

        g_ctx.localTrackA.store(false, std::memory_order_release);
        g_ctx.localTrackB.store(false, std::memory_order_release);
        DecodedTrackSource srcA, srcB;
        const bool hasLocalA = (fPath.length && srcA.open(fPath, sr));
        if (!srcB.open(tPath, sr)) {
            srcA.close();
            return;
        }
        g_ctx.localTrackA.store(hasLocalA, std::memory_order_release);
        g_ctx.localTrackB.store(true, std::memory_order_release);

        const int64_t tMixFrame = static_cast<int64_t>(std::llround(std::max(fromPos + 0.5, outroCueA) * sr));
        const int64_t inCueFrame = static_cast<int64_t>(std::llround(introCueB * sr));

        if (hasLocalA) {
            g_ctx.engine.stretcherA().prime(readDecodedCallback, &srcA, tMixFrame, 1.0);
        }
        g_ctx.engine.stretcherB().prime(readDecodedCallback, &srcB, inCueFrame, ratio);

        const double outStartSec = static_cast<double>(tMixFrame) / sr;
        const double outEndSec = outStartSec + blendSeconds;
        const double inStartSec = static_cast<double>(inCueFrame) / sr;
        const double inEndSec = inStartSec + blendSeconds;
        const double livePos = fromPos + std::max(0.0, NSProcessInfo.processInfo.systemUptime - armUptime);
        const int64_t waitFrames = std::max<int64_t>(0, static_cast<int64_t>(std::llround((outStartSec - livePos) * sr)));
        g_ctx.outStartSec.store(outStartSec, std::memory_order_release);
        g_ctx.framesUntilMix.store(waitFrames, std::memory_order_release);
        g_ctx.abortState.beginBlend(ep, sr);
        g_ctx.phase.store(static_cast<int>(DualDeckPhase::Armed), std::memory_order_release);
        setWindowMetadata(fURI, tURI, outStartSec, outEndSec, inStartSec, inEndSec);

        std::vector<float> lA(kRingMaxFrames), rA(kRingMaxFrames);
        std::vector<float> lB(kRingMaxFrames), rB(kRingMaxFrames);
        std::vector<float> interA(kRingMaxFrames * 2), interB(kRingMaxFrames * 2);
        int lastNotifiedPhase = g_ctx.phase.load(std::memory_order_acquire);

        while (!g_ctx.producerStop.load(std::memory_order_acquire) &&
               g_ctx.phase.load(std::memory_order_acquire) != static_cast<int>(DualDeckPhase::Idle)) {
            int curPhase = g_ctx.phase.load(std::memory_order_acquire);
            if (curPhase != lastNotifiedPhase) {
                lastNotifiedPhase = curPhase;
                notifyVisualRefreshAsync();
            }
            bool didWork = false;

            if (hasLocalA && SGAudioRingCount(g_ctx.deckARing) < kRingPackets - 8) {
                g_ctx.engine.stretcherA().process(readDecodedCallback, &srcA, lA.data(), rA.data(), kRingMaxFrames, g_ctx.stretchRateA);
                for (uint32_t i = 0; i < kRingMaxFrames; ++i) {
                    interA[i * 2] = lA[i];
                    interA[i * 2 + 1] = rA[i];
                }
                SGAudioStamp st{gen, 1, 0, 0, kRingMaxFrames};
                SGAudioRingWrite(g_ctx.deckARing, st, interA.data());
                didWork = true;
            }

            if (SGAudioRingCount(g_ctx.deckBRing) < kRingPackets - 8) {
                g_ctx.engine.stretcherB().process(readDecodedCallback, &srcB, lB.data(), rB.data(), kRingMaxFrames, g_ctx.stretchRateB);
                for (uint32_t i = 0; i < kRingMaxFrames; ++i) {
                    interB[i * 2] = lB[i];
                    interB[i * 2 + 1] = rB[i];
                }
                SGAudioStamp st{gen, 2, 0, 0, kRingMaxFrames};
                SGAudioRingWrite(g_ctx.deckBRing, st, interB.data());
                didWork = true;
            }

            if (g_ctx.handoverSkipRequested.load(std::memory_order_acquire) &&
                !g_ctx.handoverSkipDispatched.exchange(true, std::memory_order_acq_rel)) {
                const double targetSec = g_ctx.engine.stretcherB().deckBFrame() / sr;
                dispatch_async(dispatch_get_main_queue(), ^{
                    SGAutoMixPlayerBridgeSkipAndSeek(targetSec, nil);
                });
            }

            if (g_ctx.handoverBuffersCaptured.load(std::memory_order_acquire) &&
                !g_ctx.handoverMatchReady.load(std::memory_order_acquire)) {
                SGAutoMixHandoverMatch match = SGAutoMixMatchHandover(g_ctx.handoverTemplateMono,
                                                                      g_ctx.handoverTemplateCap,
                                                                      g_ctx.handoverWindowMono,
                                                                      g_ctx.handoverWindowCap,
                                                                      sr);
                g_ctx.handoverMatchLocked.store(match.locked, std::memory_order_release);
                g_ctx.handoverMatchReady.store(true, std::memory_order_release);
                dispatch_async(dispatch_get_main_queue(), ^{
                    SGAutoMixTelemetryRecordDualDeckTransition(match.locked, match.ncc);
                });
            }

            if (!didWork) {
                usleep(2000);
            }
        }

        srcA.close();
        srcB.close();
        clearWindowMetadata();
        int armedPhase = static_cast<int>(DualDeckPhase::Armed);
        g_ctx.phase.compare_exchange_strong(armedPhase, static_cast<int>(DualDeckPhase::Idle), std::memory_order_acq_rel);
    });
}

void SGAutoMixDualDeckSyncPosition(double posSec) {
    if (!isfinite(posSec) || posSec < 0.0) return;
    if (g_ctx.phase.load(std::memory_order_acquire) != static_cast<int>(DualDeckPhase::Armed)) return;
    const double sr = g_ctx.sampleRate;
    if (sr <= 0.0) return;
    const double outStart = g_ctx.outStartSec.load(std::memory_order_acquire);
    const int64_t waitFrames = std::max<int64_t>(0, static_cast<int64_t>(std::llround((outStart - posSec) * sr)));
    g_ctx.framesUntilMix.store(waitFrames, std::memory_order_release);
}

void SGAutoMixDualDeckDisarm(void) {
    g_ctx.producerStop.store(true, std::memory_order_release);
    g_ctx.localTrackA.store(false, std::memory_order_release);
    g_ctx.localTrackB.store(false, std::memory_order_release);
    g_ctx.abortState.clearBlend();
    g_ctx.phase.store(static_cast<int>(DualDeckPhase::Idle), std::memory_order_release);
    clearWindowMetadata();
}

void SGAutoMixDualDeckAbortNow(void) {
    g_ctx.abortState.bumpEpoch();
    g_ctx.producerStop.store(true, std::memory_order_release);
    clearWindowMetadata();
}

BOOL SGAutoMixDualDeckIsActive(void) {
    const int p = g_ctx.phase.load(std::memory_order_acquire);
    return p != static_cast<int>(DualDeckPhase::Idle) && p != static_cast<int>(DualDeckPhase::Armed);
}

BOOL SGAutoMixDualDeckCurrentWindow(NSString **outFromURI,
                                    NSString **outToURI,
                                    double *outStart,
                                    double *outEnd,
                                    double *inStart,
                                    double *inEnd) {
    const int p = g_ctx.phase.load(std::memory_order_acquire);
    if (p == static_cast<int>(DualDeckPhase::Idle) || p == static_cast<int>(DualDeckPhase::Aborting)) {
        return NO;
    }
    os_unfair_lock_lock(&g_windowLock);
    BOOL ok = g_windowValid;
    if (ok) {
        if (outFromURI) *outFromURI = g_windowFromURI;
        if (outToURI) *outToURI = g_windowToURI;
        if (outStart) *outStart = g_windowOutStart;
        if (outEnd) *outEnd = g_windowOutEnd;
        if (inStart) *inStart = g_windowInStart;
        if (inEnd) *inEnd = g_windowInEnd;
    }
    os_unfair_lock_unlock(&g_windowLock);
    return ok;
}
