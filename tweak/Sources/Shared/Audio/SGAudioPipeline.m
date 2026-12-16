#import "SGAudioPipeline.h"
#import <os/lock.h>
#import <stdatomic.h>
#import <string.h>

static _Atomic(SGAudioPullProcessor) sg_prePullProcessor;
static _Atomic(const SGAudioProcessor *) sg_autoMixProcessor;

static os_unfair_lock sg_formatLock = OS_UNFAIR_LOCK_INIT;
static AudioStreamBasicDescription sg_sourceFormat;
static bool sg_sourceFormatValid = false;

typedef struct {
    SGAudioUnderlyingPullFn fn;
    void *ctx;
} SGUnderlyingPullCtx;

static _Thread_local SGUnderlyingPullCtx sg_tlsUnderlying;

bool SGAudioPipelineRegister(SGAudioStage stage, const SGAudioProcessor *processor) {
    if (stage != SGAudioStageAutoMix || !processor) return false;
    atomic_store_explicit(&sg_autoMixProcessor, processor, memory_order_release);
    return true;
}

void SGAudioPipelineSetPrePullProcessor(SGAudioPullProcessor processor) {
    atomic_store_explicit(&sg_prePullProcessor, processor, memory_order_release);
}

void SGAudioPipelineUpdateSourceFormat(const AudioStreamBasicDescription *format, AudioUnit output) {
    if (!format || format->mSampleRate <= 0) return;
    os_unfair_lock_lock(&sg_formatLock);
    sg_sourceFormat = *format;
    sg_sourceFormatValid = true;
    os_unfair_lock_unlock(&sg_formatLock);

    const SGAudioProcessor *proc = atomic_load_explicit(&sg_autoMixProcessor, memory_order_acquire);
    if (proc && proc->prepare && output) {
        proc->prepare(output);
    }
}

bool SGAudioPipelineSourceFormat(AudioStreamBasicDescription *format) {
    if (!format) return false;
    os_unfair_lock_lock(&sg_formatLock);
    bool valid = sg_sourceFormatValid;
    if (valid) *format = sg_sourceFormat;
    os_unfair_lock_unlock(&sg_formatLock);
    return valid;
}

bool SGAudioPipelineTryPrePull(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time,
                               SGAudioUnderlyingPullFn underlying, void *context, OSStatus *outStatus) {
    SGAudioPullProcessor prePull = atomic_load_explicit(&sg_prePullProcessor, memory_order_relaxed);
    if (!prePull) return false;

    SGUnderlyingPullCtx prev = sg_tlsUnderlying;
    sg_tlsUnderlying = (SGUnderlyingPullCtx){underlying, context};
    OSStatus status = noErr;
    bool handled = prePull(frames, data, &status);
    sg_tlsUnderlying = prev;
    if (handled && outStatus) *outStatus = status;
    return handled;
}

OSStatus SGAudioPipelinePullUnderlying(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time) {
    SGUnderlyingPullCtx cur = sg_tlsUnderlying;
    if (!cur.fn) return kAudioUnitErr_Uninitialized;
    return cur.fn(cur.ctx, frames, data, time);
}

void SGAudioPipelineRunAutoMixOutput(AudioUnitRenderActionFlags *flags, const AudioTimeStamp *timestamp,
                                     UInt32 bus, UInt32 frames, AudioBufferList *data) {
    const SGAudioProcessor *proc = atomic_load_explicit(&sg_autoMixProcessor, memory_order_relaxed);
    if (!proc || !proc->output) return;
    proc->output((void *)proc, flags, timestamp, bus, frames, data);
}
