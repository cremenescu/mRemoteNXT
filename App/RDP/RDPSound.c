/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

#include "RDPSound.h"
// AudioToolbox and CoreAudio bring CoreFoundation, which has to come before winpr: see RDPCore.c.
#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/CoreAudio.h>

#include <freerdp/addin.h>
#include <freerdp/channels/rdpsnd.h>
#include <freerdp/client/channels.h>
#include <freerdp/client/rdpsnd.h>
#include <freerdp/codec/audio.h>
#include <winpr/cast.h>
#include <winpr/error.h>
#include <winpr/wlog.h>

#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define TAG "com.cremenescu.mrng.sound"

// How the sound is played. An AudioQueue that runs dry, even for a moment, never renders
// what is queued after that without a start time: the buffers keep coming back as if played,
// and nothing is heard until the queue is started again. The server's waves come at an uneven
// pace and its stream pauses whenever the remote has nothing to play, so queueing each wave as
// it came played only the first seconds of a session. Here the queue never runs dry: a few
// short buffers go round, and each one that comes back is refilled from a ring holding what the
// server sent, or with silence when nothing is waiting. After a while with nothing to play the
// queue is stopped, and the next wave starts a new one.
#define SND_BUFFERS 3
#define SND_BUFFER_MS 25
// Before playing, at the start of a sound and after the audio ran out in the middle of one,
// this much is gathered, or whatever came if it has waited this long, so that the uneven pace
// of the waves doesn't break the sound up.
#define SND_CUSHION_MS 100
// At most this much waits in the ring; beyond it the oldest is dropped.
#define SND_RING_MS 2000
// With nothing played for this long the queue is stopped: a running output keeps the Mac awake.
#define SND_IDLE_MS 2000
// Audio that runs out and comes back within this long is a gap in the sound, an underrun.
#define SND_UNDERRUN_MS 250
// Closing lets what is still waiting play out, up to this long.
#define SND_DRAIN_MAX_MS 1500
// A queue that could not start is tried again after this long, not at every wave.
#define SND_RETRY_MS 1000
// How often the level of what the queue plays is read, and how often a long sound is
// summed up in the log.
#define SND_METER_MS 200
#define SND_REPORT_MS 30000

#define SND_NS_PER_MS 1000000ull

typedef struct {
    rdpsndDevicePlugin device;          // first: FreeRDP's device pointer is this struct

    // Serialises the calls FreeRDP makes (open, play, volume, close, free). Only these calls
    // create, stop or dispose of a queue, and the queue's callbacks never take this lock, so
    // a queue can be stopped while it is held.
    pthread_mutex_t opLock;
    bool haveFormat;
    AudioStreamBasicDescription asbd;
    AudioQueueRef queue;
    AudioQueueBufferRef buffers[SND_BUFFERS];
    UINT32 volume;                      // as the server set it: left in the low word, right high
    uint64_t retryAfterNs;
    bool startFailureLogged;
    uint64_t lastMeterNs;
    uint64_t lastReportNs;

    // Shared with the queue's callbacks, which run on the queue's own threads. The format
    // fields are written with both locks held, so either lock is enough to read them.
    pthread_mutex_t ringLock;
    AudioQueueRef liveQueue;            // the queue the callbacks keep going, NULL when none
    bool playing;                       // false: the next wave starts a new queue
    UInt32 bytesPerFrame;
    UInt32 bytesPerSecond;
    UInt32 bufferBytes;
    size_t cushionBytes;
    BYTE *ring;
    size_t ringCap;
    size_t ringHead;
    size_t ringFill;
    bool buffering;                     // gathering a cushion; the queue plays silence meanwhile
    uint64_t firstDataNs;               // when the audio being gathered began to arrive
    bool ranOut;
    uint64_t ranOutNs;
    uint64_t lastAudioNs;               // when audio, not silence, last went into a buffer
    size_t slotAudio[SND_BUFFERS];      // audio, not silence, in each queued buffer
    size_t queuedAudio;

    // What the log reports about the current sound.
    uint64_t soundStartNs;
    uint64_t periodStartNs;
    UINT32 waves;
    UINT32 underruns;
    size_t droppedBytes;
    UINT32 inPeak;                      // loudest sample the server sent, 0..32768
    float outPeak;                      // loudest the queue played, 0..1, from its level meter
} MrngSound;

typedef struct {
    double soundSeconds;
    double periodSeconds;
    UINT32 waves;
    UINT32 underruns;
    unsigned droppedMs;
    double inPercent;
    double outPercent;
} SndReport;

static uint64_t snd_now(void) {
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static UINT32 snd_pcm_peak(const BYTE *data, size_t size) {
    UINT32 peak = 0;
    for (size_t i = 0; i + 1 < size; i += 2) {
        const INT32 sample = (INT16)(UINT16)(data[i] | (data[i + 1] << 8));
        const UINT32 level = (UINT32)(sample < 0 ? -sample : sample);
        if (level > peak) peak = level;
    }
    return peak;
}

// The name of the system's default output: the queue plays on it and follows it.
static void snd_output_name(char *out, size_t size) {
    snprintf(out, size, "the default output");
    AudioObjectPropertyAddress address = { kAudioHardwarePropertyDefaultOutputDevice,
                                           kAudioObjectPropertyScopeGlobal,
                                           kAudioObjectPropertyElementMain };
    AudioDeviceID device = kAudioObjectUnknown;
    UInt32 length = sizeof(device);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &length,
                                   &device) != noErr || device == kAudioObjectUnknown)
        return;
    CFStringRef name = NULL;
    length = sizeof(name);
    address.mSelector = kAudioObjectPropertyName;
    if (AudioObjectGetPropertyData(device, &address, 0, NULL, &length, &name) != noErr || !name)
        return;
    if (!CFStringGetCString(name, out, (CFIndex)size, kCFStringEncodingUTF8))
        snprintf(out, size, "the default output");
    CFRelease(name);
}

// Caller holds ringLock. Takes the counts of the period that ends at endNs and starts the next.
static void snd_take_report_locked(MrngSound *snd, uint64_t endNs, SndReport *report) {
    if (endNs < snd->periodStartNs) endNs = snd->periodStartNs;
    report->soundSeconds = (double)(endNs - snd->soundStartNs) / 1e9;
    report->periodSeconds = (double)(endNs - snd->periodStartNs) / 1e9;
    report->waves = snd->waves;
    report->underruns = snd->underruns;
    report->droppedMs = snd->bytesPerSecond
        ? (unsigned)(snd->droppedBytes * 1000 / snd->bytesPerSecond) : 0;
    report->inPercent = snd->inPeak * 100.0 / 32768.0;
    report->outPercent = snd->outPeak * 100.0;
    snd->periodStartNs = endNs;
    snd->waves = 0;
    snd->underruns = 0;
    snd->droppedBytes = 0;
    snd->inPeak = 0;
    snd->outPeak = 0;
}

// An input peak well above zero with an output peak of zero means the queue is not playing
// what it is given; both at zero, the server sent silence.
static void snd_log_report(const char *what, const SndReport *report) {
    WLog_INFO(TAG, "%s after %.1f s; in the last %.1f s: %u waves, input peak %.0f%%, output "
              "peak %.0f%%, %u underrun(s), %u ms dropped", what, report->soundSeconds,
              report->periodSeconds, (unsigned)report->waves, report->inPercent,
              report->outPercent, (unsigned)report->underruns, report->droppedMs);
}

// Caller holds ringLock.
static void snd_ring_write_locked(MrngSound *snd, const BYTE *data, size_t size) {
    if (snd->ringCap == 0) {            // no format taken yet, so no ring: nowhere to keep it
        snd->droppedBytes += size;
        return;
    }
    if (size > snd->ringCap) {          // more than the ring holds: keep the newest
        snd->droppedBytes += size - snd->ringCap;
        data += size - snd->ringCap;
        size = snd->ringCap;
    }
    const size_t room = snd->ringCap - snd->ringFill;
    if (size > room) {                  // drop the oldest to make room
        const size_t drop = size - room;
        snd->ringHead = (snd->ringHead + drop) % snd->ringCap;
        snd->ringFill -= drop;
        snd->droppedBytes += drop;
    }
    const size_t tail = (snd->ringHead + snd->ringFill) % snd->ringCap;
    const size_t first = size < snd->ringCap - tail ? size : snd->ringCap - tail;
    memcpy(snd->ring + tail, data, first);
    memcpy(snd->ring, data + first, size - first);
    snd->ringFill += size;
}

// Caller holds ringLock.
static void snd_ring_read_locked(MrngSound *snd, BYTE *out, size_t size) {
    const size_t first = size < snd->ringCap - snd->ringHead ? size : snd->ringCap - snd->ringHead;
    memcpy(out, snd->ring + snd->ringHead, first);
    memcpy(out + first, snd->ring, size - first);
    snd->ringHead = (snd->ringHead + size) % snd->ringCap;
    snd->ringFill -= size;
}

// Caller holds ringLock. Fills a buffer about to be queued: audio from the ring when there is
// some to play, silence for the rest.
static void snd_fill_locked(MrngSound *snd, AudioQueueBufferRef buffer, uint64_t now) {
    if (snd->buffering && snd->ringFill > 0 &&
        (snd->ringFill >= snd->cushionBytes ||
         now - snd->firstDataNs >= SND_CUSHION_MS * SND_NS_PER_MS))
        snd->buffering = false;
    const size_t want = snd->bufferBytes;
    size_t take = 0;
    if (!snd->buffering) {
        take = snd->ringFill < want ? snd->ringFill : want;
        snd_ring_read_locked(snd, buffer->mAudioData, take);
        if (take < want) {              // ran out: gather a cushion again before going on
            snd->buffering = true;
            snd->firstDataNs = 0;
            snd->ranOut = true;
            snd->ranOutNs = now;
        }
    }
    memset((BYTE *)buffer->mAudioData + take, 0, want - take);
    buffer->mAudioDataByteSize = (UInt32)want;
    const size_t slot = (size_t)(uintptr_t)buffer->mUserData;
    snd->slotAudio[slot] = take;
    snd->queuedAudio += take;
    if (take > 0) snd->lastAudioNs = now;
}

// The queue broke while playing. Nothing is done to it here, on its own thread: the next wave
// starts a new one.
static void snd_queue_failed(MrngSound *snd, AudioQueueRef queue, const char *what, OSStatus st) {
    pthread_mutex_lock(&snd->ringLock);
    const bool current = queue == snd->liveQueue && snd->playing;
    if (current) snd->playing = false;
    pthread_mutex_unlock(&snd->ringLock);
    if (current) WLog_WARN(TAG, "%s (%d); the next wave starts a new queue", what, (int)st);
}

// A buffer the queue is done with: refilled and queued again, unless the sound has ended.
static void snd_output(void *user, AudioQueueRef queue, AudioQueueBufferRef buffer) {
    MrngSound *snd = user;
    const uint64_t now = snd_now();
    bool requeue = false;
    bool ended = false;
    SndReport report;
    pthread_mutex_lock(&snd->ringLock);
    const size_t slot = (size_t)(uintptr_t)buffer->mUserData;
    if (queue == snd->liveQueue && slot < SND_BUFFERS) {
        snd->queuedAudio -= snd->slotAudio[slot];
        snd->slotAudio[slot] = 0;
    }
    if (queue == snd->liveQueue && slot < SND_BUFFERS && snd->playing) {
        if (snd->ringFill == 0 && snd->queuedAudio == 0 &&
            now - snd->lastAudioNs >= SND_IDLE_MS * SND_NS_PER_MS) {
            snd->playing = false;
            snd_take_report_locked(snd, snd->lastAudioNs, &report);
            ended = true;
        } else {
            snd_fill_locked(snd, buffer, now);
            requeue = true;
        }
    }
    pthread_mutex_unlock(&snd->ringLock);
    if (requeue) {
        const OSStatus st = AudioQueueEnqueueBuffer(queue, buffer, 0, NULL);
        if (st != noErr) snd_queue_failed(snd, queue, "a sound buffer could not be queued", st);
    } else if (ended) {
        // The buffers still queued hold silence: let them finish, then the queue stops.
        AudioQueueStop(queue, false);
        snd_log_report("sound ended", &report);
    }
}

static void snd_property_changed(void *user, AudioQueueRef queue, AudioQueuePropertyID id) {
    MrngSound *snd = user;
    if (id == kAudioQueueProperty_IsRunning) {
        UInt32 running = 1;
        UInt32 size = sizeof(running);
        if (AudioQueueGetProperty(queue, id, &running, &size) == noErr && !running)
            snd_queue_failed(snd, queue, "the audio queue stopped by itself", noErr);
    } else if (id == kAudioQueueProperty_CurrentDevice) {
        char name[256];
        snd_output_name(name, sizeof(name));
        WLog_INFO(TAG, "the sound follows the default output to %s", name);
    }
}

// Caller holds opLock. Stops and disposes of the queue, if there is one. When what is not
// NULL and a sound was playing, its summary is logged under that name.
static void snd_teardown_locked(MrngSound *snd, const char *what) {
    AudioQueueRef queue = snd->queue;
    if (!queue) return;
    SndReport report;
    bool reported = false;
    pthread_mutex_lock(&snd->ringLock);
    if (what && snd->playing) {
        snd_take_report_locked(snd, snd_now(), &report);
        reported = true;
    }
    snd->liveQueue = NULL;
    snd->playing = false;
    pthread_mutex_unlock(&snd->ringLock);

    AudioQueueRemovePropertyListener(queue, kAudioQueueProperty_IsRunning, snd_property_changed, snd);
    AudioQueueRemovePropertyListener(queue, kAudioQueueProperty_CurrentDevice, snd_property_changed,
                                     snd);
    AudioQueueStop(queue, true);
    AudioQueueDispose(queue, true);     // its buffers go with it
    snd->queue = NULL;
    memset(snd->buffers, 0, sizeof(snd->buffers));

    pthread_mutex_lock(&snd->ringLock);
    snd->queuedAudio = 0;
    memset(snd->slotAudio, 0, sizeof(snd->slotAudio));
    pthread_mutex_unlock(&snd->ringLock);
    if (reported) snd_log_report(what, &report);
}

// Caller holds opLock.
static void snd_apply_volume_locked(MrngSound *snd) {
    if (!snd->queue) return;
    const UINT32 left = snd->volume & 0xFFFF;
    const UINT32 right = (snd->volume >> 16) & 0xFFFF;
    // An AudioQueue has one gain for all channels: the average of the two keeps a balance
    // setting on the server from muting the sound here.
    const AudioQueueParameterValue gain = (AudioQueueParameterValue)((left + right) / 2) / 65535.0f;
    AudioQueueSetParameter(snd->queue, kAudioQueueParam_Volume, gain);
}

// Caller holds opLock. Starts a queue for the sound that begins now: a new one every time, so
// that nothing is reused from a queue that stopped or from an output that went away since.
static void snd_start_locked(MrngSound *snd, uint64_t now) {
    if (now < snd->retryAfterNs) return;
    snd_teardown_locked(snd, NULL);

    AudioQueueRef queue = NULL;
    const char *step = "AudioQueueNewOutput";
    // No run loop: the callbacks run on the queue's own threads.
    OSStatus st = AudioQueueNewOutput(&snd->asbd, snd_output, snd, NULL, NULL, 0, &queue);
    for (size_t i = 0; st == noErr && i < SND_BUFFERS; i++) {
        step = "AudioQueueAllocateBuffer";
        st = AudioQueueAllocateBuffer(queue, snd->bufferBytes, &snd->buffers[i]);
        if (st == noErr) snd->buffers[i]->mUserData = (void *)(uintptr_t)i;
    }
    if (st != noErr && queue) {
        AudioQueueDispose(queue, true);
        memset(snd->buffers, 0, sizeof(snd->buffers));
    }
    if (st == noErr) {
        snd->queue = queue;
        const UInt32 on = 1;
        AudioQueueSetProperty(queue, kAudioQueueProperty_EnableLevelMetering, &on, sizeof(on));
        AudioQueueAddPropertyListener(queue, kAudioQueueProperty_IsRunning, snd_property_changed, snd);
        AudioQueueAddPropertyListener(queue, kAudioQueueProperty_CurrentDevice, snd_property_changed,
                                      snd);
        snd_apply_volume_locked(snd);

        pthread_mutex_lock(&snd->ringLock);
        snd->liveQueue = queue;
        snd->playing = true;
        snd->buffering = true;
        snd->firstDataNs = snd->ringFill > 0 ? now : 0;
        snd->ranOut = false;
        snd->lastAudioNs = now;
        snd->queuedAudio = 0;
        memset(snd->slotAudio, 0, sizeof(snd->slotAudio));
        snd->soundStartNs = now;
        snd->periodStartNs = now;
        snd->waves = 0;
        snd->underruns = 0;
        snd->droppedBytes = 0;
        snd->inPeak = 0;
        snd->outPeak = 0;
        for (size_t i = 0; i < SND_BUFFERS; i++) snd_fill_locked(snd, snd->buffers[i], now);
        pthread_mutex_unlock(&snd->ringLock);

        for (size_t i = 0; st == noErr && i < SND_BUFFERS; i++) {
            step = "AudioQueueEnqueueBuffer";
            st = AudioQueueEnqueueBuffer(queue, snd->buffers[i], 0, NULL);
        }
        if (st == noErr) {
            step = "AudioQueueStart";
            st = AudioQueueStart(queue, NULL);
        }
        if (st != noErr) snd_teardown_locked(snd, NULL);
    }
    if (st != noErr) {
        snd->retryAfterNs = now + SND_RETRY_MS * SND_NS_PER_MS;
        if (!snd->startFailureLogged) {
            snd->startFailureLogged = true;
            WLog_ERR(TAG, "the sound could not start: %s failed with %d", step, (int)st);
        }
        return;
    }
    snd->retryAfterNs = 0;
    snd->startFailureLogged = false;
    snd->lastMeterNs = now;
    snd->lastReportNs = now;
    char name[256];
    snd_output_name(name, sizeof(name));
    WLog_INFO(TAG, "sound started: %u Hz, %u channel(s), on %s", (unsigned)snd->asbd.mSampleRate,
              (unsigned)snd->asbd.mChannelsPerFrame, name);
}

// Caller holds opLock and ringLock. Takes in one wave the server sent.
static void snd_take_wave_locked(MrngSound *snd, const BYTE *data, size_t size, UINT32 peak,
                                 uint64_t now) {
    if (size > 0) {
        snd_ring_write_locked(snd, data, size);
        if (snd->buffering && snd->firstDataNs == 0) {
            snd->firstDataNs = now;
            if (snd->ranOut && now - snd->ranOutNs < SND_UNDERRUN_MS * SND_NS_PER_MS)
                snd->underruns++;
            snd->ranOut = false;
        }
    }
    snd->waves++;
    if (peak > snd->inPeak) snd->inPeak = peak;
}

// Caller holds opLock. Reads the level of what the queue plays now and then, and sums up a
// long sound in the log now and then.
static void snd_watch_locked(MrngSound *snd, uint64_t now) {
    if (!snd->queue) return;
    if (now - snd->lastMeterNs >= SND_METER_MS * SND_NS_PER_MS) {
        snd->lastMeterNs = now;
        AudioQueueLevelMeterState levels[2];
        UInt32 size = snd->asbd.mChannelsPerFrame * (UInt32)sizeof(levels[0]);
        if (AudioQueueGetProperty(snd->queue, kAudioQueueProperty_CurrentLevelMeter, levels,
                                  &size) == noErr) {
            float peak = 0;
            for (size_t c = 0; c < size / sizeof(levels[0]); c++)
                if (levels[c].mPeakPower > peak) peak = levels[c].mPeakPower;
            pthread_mutex_lock(&snd->ringLock);
            if (peak > snd->outPeak) snd->outPeak = peak;
            pthread_mutex_unlock(&snd->ringLock);
        }
    }
    if (now - snd->lastReportNs >= SND_REPORT_MS * SND_NS_PER_MS) {
        snd->lastReportNs = now;
        SndReport report;
        pthread_mutex_lock(&snd->ringLock);
        const bool playing = snd->playing;
        if (playing) snd_take_report_locked(snd, now, &report);
        pthread_mutex_unlock(&snd->ringLock);
        if (playing) snd_log_report("sound still playing", &report);
    }
}

// 16-bit PCM, mono or stereo. Anything else the server offers (ADPCM, AAC, MP3...) rdpsnd
// decodes to 16-bit PCM itself before handing it to Play.
static BOOL snd_format_supported(rdpsndDevicePlugin *device, const AUDIO_FORMAT *format) {
    (void)device;
    return format && format->wFormatTag == WAVE_FORMAT_PCM && format->wBitsPerSample == 16 &&
           (format->nChannels == 1 || format->nChannels == 2) &&
           format->nSamplesPerSec >= 8000 && format->nSamplesPerSec <= 192000;
}

// Only takes the format: the queue starts with the first wave. FreeRDP 3.27 never calls
// Close when the server ends a stream, and Play may come after a Close without a new Open, so
// the format stays until another Open or Free.
static BOOL snd_open(rdpsndDevicePlugin *device, const AUDIO_FORMAT *format, UINT32 latency) {
    (void)latency;
    MrngSound *snd = (MrngSound *)device;
    if (!snd || !snd_format_supported(device, format)) return FALSE;

    const UInt32 bytesPerFrame = 2u * format->nChannels;
    const UInt32 bytesPerSecond = format->nSamplesPerSec * bytesPerFrame;
    size_t ringCap = (size_t)bytesPerSecond * SND_RING_MS / 1000;
    ringCap -= ringCap % bytesPerFrame;
    UInt32 bufferBytes = bytesPerSecond * SND_BUFFER_MS / 1000;
    bufferBytes -= bufferBytes % bytesPerFrame;

    pthread_mutex_lock(&snd->opLock);
    snd_teardown_locked(snd, "sound closed");
    BYTE *ring = snd->ring;
    if (!ring || snd->ringCap != ringCap) {
        ring = realloc(snd->ring, ringCap);
        if (!ring) {
            snd->haveFormat = false;
            pthread_mutex_unlock(&snd->opLock);
            WLog_ERR(TAG, "no memory for the sound ring");
            return FALSE;
        }
    }
    AudioStreamBasicDescription asbd = {0};
    asbd.mSampleRate = format->nSamplesPerSec;
    asbd.mFormatID = kAudioFormatLinearPCM;
    asbd.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    asbd.mChannelsPerFrame = format->nChannels;
    asbd.mBitsPerChannel = 16;
    asbd.mBytesPerFrame = bytesPerFrame;
    asbd.mFramesPerPacket = 1;
    asbd.mBytesPerPacket = bytesPerFrame;
    snd->asbd = asbd;

    pthread_mutex_lock(&snd->ringLock);
    snd->ring = ring;
    snd->ringCap = ringCap;
    snd->ringHead = 0;
    snd->ringFill = 0;
    snd->bytesPerFrame = bytesPerFrame;
    snd->bytesPerSecond = bytesPerSecond;
    snd->bufferBytes = bufferBytes;
    snd->cushionBytes = (size_t)bytesPerSecond * SND_CUSHION_MS / 1000;
    pthread_mutex_unlock(&snd->ringLock);

    snd->haveFormat = true;
    snd->retryAfterNs = 0;
    snd->startFailureLogged = false;
    pthread_mutex_unlock(&snd->opLock);
    return TRUE;
}

// Returns how much audio is waiting to be heard, in milliseconds: rdpsnd adds it to the
// timestamp of its wave confirm, which is how the server learns the render latency.
static UINT snd_play(rdpsndDevicePlugin *device, const BYTE *data, size_t size) {
    MrngSound *snd = (MrngSound *)device;
    if (!snd || !data) return 0;

    pthread_mutex_lock(&snd->opLock);
    if (!snd->haveFormat) {
        pthread_mutex_unlock(&snd->opLock);
        return 0;
    }
    const uint64_t now = snd_now();
    size -= size % snd->bytesPerFrame;
    const UINT32 peak = snd_pcm_peak(data, size);

    // Taken in only while a queue plays, in the same hold of the lock as the check: the
    // callback that ends a sound decides under that lock too, so a wave is never left in the
    // ring of a queue that is stopping.
    pthread_mutex_lock(&snd->ringLock);
    bool taken = snd->playing;
    if (taken) snd_take_wave_locked(snd, data, size, peak, now);
    pthread_mutex_unlock(&snd->ringLock);
    if (!taken) {
        snd_start_locked(snd, now);
        pthread_mutex_lock(&snd->ringLock);
        taken = snd->playing;
        if (taken) snd_take_wave_locked(snd, data, size, peak, now);
        pthread_mutex_unlock(&snd->ringLock);
    }

    UINT latency = 0;
    if (taken) {
        pthread_mutex_lock(&snd->ringLock);
        latency = (UINT)((snd->ringFill + snd->queuedAudio) * 1000 / snd->bytesPerSecond);
        pthread_mutex_unlock(&snd->ringLock);
        snd_watch_locked(snd, now);
    }
    pthread_mutex_unlock(&snd->opLock);
    return latency;
}

static UINT32 snd_get_volume(rdpsndDevicePlugin *device) {
    MrngSound *snd = (MrngSound *)device;
    if (!snd) return 0;
    pthread_mutex_lock(&snd->opLock);
    const UINT32 volume = snd->volume;
    pthread_mutex_unlock(&snd->opLock);
    return volume;
}

static BOOL snd_set_volume(rdpsndDevicePlugin *device, UINT32 value) {
    MrngSound *snd = (MrngSound *)device;
    if (!snd) return FALSE;
    pthread_mutex_lock(&snd->opLock);
    snd->volume = value;
    snd_apply_volume_locked(snd);
    pthread_mutex_unlock(&snd->opLock);
    return TRUE;
}

static void snd_close(rdpsndDevicePlugin *device) {
    MrngSound *snd = (MrngSound *)device;
    if (!snd) return;
    pthread_mutex_lock(&snd->opLock);
    // Let what is still waiting play out, so that a close doesn't clip the end of a sound.
    for (unsigned waited = 0; waited < SND_DRAIN_MAX_MS; waited += 10) {
        pthread_mutex_lock(&snd->ringLock);
        const bool pending = snd->playing && (snd->ringFill > 0 || snd->queuedAudio > 0);
        pthread_mutex_unlock(&snd->ringLock);
        if (!pending) break;
        usleep(10 * 1000);
    }
    snd_teardown_locked(snd, "sound closed");
    pthread_mutex_lock(&snd->ringLock);
    snd->ringHead = 0;
    snd->ringFill = 0;
    pthread_mutex_unlock(&snd->ringLock);
    pthread_mutex_unlock(&snd->opLock);
}

static void snd_free(rdpsndDevicePlugin *device) {
    MrngSound *snd = (MrngSound *)device;
    if (!snd) return;
    pthread_mutex_lock(&snd->opLock);
    snd_teardown_locked(snd, NULL);     // the session is ending: no point playing out the rest
    pthread_mutex_unlock(&snd->opLock);
    pthread_mutex_destroy(&snd->opLock);
    pthread_mutex_destroy(&snd->ringLock);
    free(snd->ring);
    free(snd);
}

static UINT VCAPITYPE snd_entry(PFREERDP_RDPSND_DEVICE_ENTRY_POINTS ep) {
    if (!ep || !ep->pRegisterRdpsndDevice) return ERROR_INVALID_PARAMETER;
    MrngSound *snd = calloc(1, sizeof(*snd));
    if (!snd) return CHANNEL_RC_NO_MEMORY;
    pthread_mutex_init(&snd->opLock, NULL);
    pthread_mutex_init(&snd->ringLock, NULL);
    snd->volume = 0xFFFFFFFF;           // full on both channels until the server says otherwise
    snd->device.FormatSupported = snd_format_supported;
    snd->device.Open = snd_open;
    snd->device.GetVolume = snd_get_volume;
    snd->device.SetVolume = snd_set_volume;
    snd->device.Play = snd_play;
    snd->device.Close = snd_close;
    snd->device.Free = snd_free;
    ep->pRegisterRdpsndDevice(ep->rdpsnd, &snd->device);
    WLog_INFO(TAG, "AudioQueue sound backend loaded");
    return CHANNEL_RC_OK;
}

// rdpsnd asks for its backend by subsystem name: ours for "mrng" and for "mac", whose
// AVAudioEngine would end the app; everything else goes to FreeRDP's own lookup.
static PVIRTUALCHANNELENTRY snd_addin_provider(LPCSTR name, LPCSTR subsystem, LPCSTR type,
                                               DWORD flags) {
    if (name && subsystem && strcmp(name, RDPSND_CHANNEL_NAME) == 0 &&
        (strcmp(subsystem, RDPSOUND_SUBSYSTEM) == 0 || strcmp(subsystem, "mac") == 0)) {
        PFREERDP_RDPSND_DEVICE_ENTRY entry = snd_entry;
        return WINPR_FUNC_PTR_CAST(entry, PVIRTUALCHANNELENTRY);
    }
    return freerdp_channels_load_static_addin_entry(name, subsystem, type, flags);
}

void rdpsound_register_provider(void) {
    if (freerdp_register_addin_provider(snd_addin_provider, 0) != CHANNEL_RC_OK)
        WLog_ERR(TAG, "could not register the sound backend");
}
