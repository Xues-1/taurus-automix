#pragma once
#import <AudioToolbox/AudioToolbox.h>
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum {
    SGAudioStageSing,
    SGAudioStageSpeedPitch,
    SGAudioStageAutoMix,
    SGAudioStageEffects,
    SGAudioStageHaptics,
    SGAudioStageCount
} SGAudioStage;

typedef struct {
    // Non-render thread: start or format change, before output is started.
    void (*prepare)(AudioUnit output);
    // Render thread: output-domain processors run once, in the order above.
    AURenderCallback output;
} SGAudioProcessor;

// Register immutable, process-lifetime storage, during startup only.
bool SGAudioPipelineRegister(SGAudioStage stage, const SGAudioProcessor *processor);
bool SGAudioPipelineSourceFormat(AudioStreamBasicDescription *format); // off-render snapshot

// A pull processor either handles the buffer (including an error) or leaves source unconsumed.
typedef bool (*SGAudioPullProcessor)(UInt32 frames, AudioBufferList *data, OSStatus *status);
// Pre-pull processor runs inside SpeedPitch's pullSource() BEFORE SpeedPitch and AudioEffects.
// When NULL (default / inactive), overhead is a single relaxed atomic load and 100% bit-exact passthrough.
void SGAudioPipelineSetPrePullProcessor(SGAudioPullProcessor processor);
// Pulls/drains underlying source PCM without re-entering the pre-pull processor.
OSStatus SGAudioPipelinePullUnderlying(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time);

// Internal bridge hooks called by Shared/Player/SpeedPitch.
typedef OSStatus (*SGAudioUnderlyingPullFn)(void *context, UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time);
void SGAudioPipelineUpdateSourceFormat(const AudioStreamBasicDescription *format, AudioUnit output);
bool SGAudioPipelineTryPrePull(UInt32 frames, AudioBufferList *data, const AudioTimeStamp *time,
                               SGAudioUnderlyingPullFn underlying, void *context, OSStatus *outStatus);
void SGAudioPipelineRunAutoMixOutput(AudioUnitRenderActionFlags *flags, const AudioTimeStamp *timestamp,
                                     UInt32 bus, UInt32 frames, AudioBufferList *data);

#ifdef __cplusplus
}
#endif
