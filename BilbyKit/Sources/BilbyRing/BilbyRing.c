#include "BilbyRing.h"

#include <mach/mach_time.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#pragma clang diagnostic error "-Wfunction-effects"

uint64_t mach_absolute_time(void) CA_REALTIME_API;
uint64_t mach_continuous_time(void) CA_REALTIME_API;

struct BilbyRing {
    _Atomic(uint64_t) packetsWritten;
    _Atomic(uint64_t) packetsRead;
    _Atomic(uint64_t) samplesRead;
    _Atomic(uint64_t) droppedFrames;
    uint64_t samplesWritten;
    uint64_t sampleCapacity;
    uint64_t packetCapacity;
    uint32_t firstBuffer;
    BilbyRingPacket *packets;
    float *samples;
};

static void bilby_ring_touch(void *memory, size_t size) {
    volatile uint8_t *bytes = memory;
    size_t page = (size_t)getpagesize();
    for (size_t offset = 0; offset < size; offset += page) {
        bytes[offset] = 0;
    }
}

BilbyRing *bilby_ring_create(uint32_t sampleCapacity, uint32_t packetCapacity, uint32_t firstBuffer) {
    if (sampleCapacity == 0 || packetCapacity == 0) {
        return NULL;
    }
    BilbyRing *ring = calloc(1, sizeof(BilbyRing));
    if (ring == NULL) {
        return NULL;
    }
    ring->samples = calloc(sampleCapacity, sizeof(float));
    ring->packets = calloc(packetCapacity, sizeof(BilbyRingPacket));
    if (ring->samples == NULL || ring->packets == NULL) {
        bilby_ring_destroy(ring);
        return NULL;
    }
    bilby_ring_touch(ring->samples, sampleCapacity * sizeof(float));
    bilby_ring_touch(ring->packets, packetCapacity * sizeof(BilbyRingPacket));
    ring->sampleCapacity = sampleCapacity;
    ring->packetCapacity = packetCapacity;
    ring->firstBuffer = firstBuffer;
    atomic_init(&ring->packetsWritten, 0);
    atomic_init(&ring->packetsRead, 0);
    atomic_init(&ring->samplesRead, 0);
    atomic_init(&ring->droppedFrames, 0);
    return ring;
}

void bilby_ring_destroy(BilbyRing *ring) {
    free(ring->samples);
    free(ring->packets);
    free(ring);
}

static uint32_t bilby_ring_frames(
    const AudioBufferList *buffers, uint32_t first, uint32_t *channels) CA_REALTIME_API {
    uint32_t frames = UINT32_MAX;
    uint32_t total = 0;
    for (uint32_t index = first; index < buffers->mNumberBuffers; index++) {
        const AudioBuffer *buffer = &buffers->mBuffers[index];
        if (buffer->mNumberChannels == 0 || buffer->mData == NULL) {
            return 0;
        }
        uint32_t bufferFrames = buffer->mDataByteSize / (uint32_t)sizeof(float) / buffer->mNumberChannels;
        if (bufferFrames < frames) {
            frames = bufferFrames;
        }
        total += buffer->mNumberChannels;
    }
    *channels = total;
    return total == 0 ? 0 : frames;
}

static void bilby_ring_interleave(float *destination, const AudioBufferList *buffers, uint32_t first, uint32_t frames,
    uint32_t channels) CA_REALTIME_API {
    if (buffers->mNumberBuffers == first + 1) {
        memcpy(destination, buffers->mBuffers[first].mData, (size_t)frames * channels * sizeof(float));
        return;
    }
    uint32_t offset = 0;
    for (uint32_t index = first; index < buffers->mNumberBuffers; index++) {
        const AudioBuffer *buffer = &buffers->mBuffers[index];
        const float *source = buffer->mData;
        uint32_t width = buffer->mNumberChannels;
        for (uint32_t frame = 0; frame < frames; frame++) {
            for (uint32_t channel = 0; channel < width; channel++) {
                destination[(size_t)frame * channels + offset + channel] = source[(size_t)frame * width + channel];
            }
        }
        offset += width;
    }
}

bool bilby_ring_write(BilbyRing *ring, uint64_t hostTime, const AudioBufferList *buffers) CA_REALTIME_API {
    uint64_t readContinuous = mach_continuous_time();
    uint64_t readAbsolute = mach_absolute_time();
    uint32_t channels = 0;
    uint32_t frames = bilby_ring_frames(buffers, ring->firstBuffer, &channels);
    if (frames == 0) {
        return true;
    }
    uint64_t count = (uint64_t)frames * channels;
    uint64_t packet = atomic_load_explicit(&ring->packetsWritten, memory_order_relaxed);
    uint64_t start = ring->samplesWritten;
    uint64_t offset = start % ring->sampleCapacity;
    if (offset + count > ring->sampleCapacity) {
        start += ring->sampleCapacity - offset;
    }
    uint64_t packetsRead = atomic_load_explicit(&ring->packetsRead, memory_order_acquire);
    uint64_t samplesRead = atomic_load_explicit(&ring->samplesRead, memory_order_acquire);
    if (packet - packetsRead >= ring->packetCapacity || start + count - samplesRead > ring->sampleCapacity) {
        atomic_fetch_add_explicit(&ring->droppedFrames, frames, memory_order_relaxed);
        return false;
    }
    bilby_ring_interleave(ring->samples + start % ring->sampleCapacity, buffers, ring->firstBuffer, frames, channels);
    ring->packets[packet % ring->packetCapacity] = (BilbyRingPacket){
        .hostTime = hostTime,
        .readAbsolute = readAbsolute,
        .readContinuous = readContinuous,
        .sampleStart = start,
        .frameCount = frames,
        .channelCount = channels,
    };
    ring->samplesWritten = start + count;
    atomic_store_explicit(&ring->packetsWritten, packet + 1, memory_order_release);
    return true;
}

OSStatus bilby_ring_input_proc(
    AudioObjectID device,
    const AudioTimeStamp *now,
    const AudioBufferList *input,
    const AudioTimeStamp *inputTime,
    AudioBufferList *output,
    const AudioTimeStamp *outputTime,
    void *context) CA_REALTIME_API {
    if (context != NULL) {
        uint64_t hostTime = (inputTime->mFlags & kAudioTimeStampHostTimeValid) ? inputTime->mHostTime : now->mHostTime;
        bilby_ring_write(context, hostTime, input);
    }
    return kAudioHardwareNoError;
}

bool bilby_ring_peek(BilbyRing *ring, BilbyRingPacket *packet, const float **samples) {
    uint64_t read = atomic_load_explicit(&ring->packetsRead, memory_order_relaxed);
    if (read == atomic_load_explicit(&ring->packetsWritten, memory_order_acquire)) {
        return false;
    }
    *packet = ring->packets[read % ring->packetCapacity];
    *samples = ring->samples + packet->sampleStart % ring->sampleCapacity;
    return true;
}

void bilby_ring_release(BilbyRing *ring) {
    uint64_t read = atomic_load_explicit(&ring->packetsRead, memory_order_relaxed);
    if (read == atomic_load_explicit(&ring->packetsWritten, memory_order_acquire)) {
        return;
    }
    BilbyRingPacket packet = ring->packets[read % ring->packetCapacity];
    uint64_t end = packet.sampleStart + (uint64_t)packet.frameCount * packet.channelCount;
    atomic_store_explicit(&ring->samplesRead, end, memory_order_release);
    atomic_store_explicit(&ring->packetsRead, read + 1, memory_order_release);
}

uint64_t bilby_ring_dropped_frames(BilbyRing *ring) {
    return atomic_load_explicit(&ring->droppedFrames, memory_order_relaxed);
}
