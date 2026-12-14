#ifndef BILBY_RING_H
#define BILBY_RING_H

#include <CoreAudio/AudioHardware.h>
#include <stdbool.h>
#include <stdint.h>

#pragma clang assume_nonnull begin

typedef struct BilbyRing BilbyRing;

typedef struct {
    uint64_t hostTime;
    uint64_t readAbsolute;
    uint64_t readContinuous;
    uint64_t sampleStart;
    uint32_t frameCount;
    uint32_t channelCount;
} BilbyRingPacket;

BilbyRing *_Nullable bilby_ring_create(uint32_t sampleCapacity, uint32_t packetCapacity, uint32_t firstBuffer);
void bilby_ring_destroy(BilbyRing *ring);

bool bilby_ring_write(BilbyRing *ring, uint64_t hostTime, const AudioBufferList *buffers) CA_REALTIME_API;

OSStatus bilby_ring_input_proc(
    AudioObjectID device,
    const AudioTimeStamp *now,
    const AudioBufferList *input,
    const AudioTimeStamp *inputTime,
    AudioBufferList *output,
    const AudioTimeStamp *outputTime,
    void *_Nullable context) CA_REALTIME_API;

bool bilby_ring_peek(BilbyRing *ring, BilbyRingPacket *packet, const float *_Nullable *_Nonnull samples);
void bilby_ring_release(BilbyRing *ring);
uint64_t bilby_ring_dropped_frames(BilbyRing *ring);

#pragma clang assume_nonnull end

#endif
