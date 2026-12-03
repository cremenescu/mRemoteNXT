/* SPDX-License-Identifier: GPL-2.0-or-later
 * mRemoteNXT — Copyright (c) 2026 Razvan Cremenescu
 * See LICENSE for full text.
 */

#include "RDPSound.h"
// AudioToolbox brings CoreFoundation, which has to come before winpr: see RDPCore.c.
#include <AudioToolbox/AudioToolbox.h>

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
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define TAG "com.cremenescu.mrng.sound"

// Each queue buffer holds about this much audio; a wave PDU larger than one buffer is
// spread over several.
#define SND_BUFFER_MS 100
// At most this many buffers per open device, about three seconds of audio. With all of them
// queued, that much is already waiting to be played and new audio is dropped; rdpsnd's own
// overrun check normally drops it long before.
#define SND_MAX_BUFFERS 32
// Closing lets what is already queued play out (the server closes the stream right after
// its last wave, so stopping at once would clip the end of every sound), up to this long.
#define SND_DRAIN_MAX_MS 1500

typedef struct {
    rdpsndDevicePlugin device;          // first: FreeRDP's device pointer is this struct

    // Serialises the calls FreeRDP makes (open, play, volume, close, free). The queue's
    // completion callback never takes it, so the queue can be stopped while holding it.
    pthread_mutex_t opLock;
    AudioQueueRef queue;
    bool running;
    bool startFailed;
    UInt32 bytesPerFrame;
    UInt32 bytesPerSecond;
    UInt32 bufferBytes;
    UINT32 volume;                      // as the server set it: left in the low word, right high

    // Buffers the queue is done with and how much audio is still queued, shared with the
    // completion callback, which runs on one of the queue's own threads.
    pthread_mutex_t poolLock;
    AudioQueueBufferRef idle[SND_MAX_BUFFERS];
    int idleCount;
    int allocated;
    size_t queuedBytes;
    bool warnedFull;
} MrngSound;

static void snd_buffer_done(void *user, AudioQueueRef queue, AudioQueueBufferRef buffer) {
    (void)queue;
    MrngSound *snd = user;
    pthread_mutex_lock(&snd->poolLock);
    if (snd->idleCount < SND_MAX_BUFFERS) snd->idle[snd->idleCount++] = buffer;
    const size_t n = buffer->mAudioDataByteSize;
    snd->queuedBytes = snd->queuedBytes > n ? snd->queuedBytes - n : 0;
    pthread_mutex_unlock(&snd->poolLock);
}

static size_t snd_pending(MrngSound *snd) {
    pthread_mutex_lock(&snd->poolLock);
    const size_t pending = snd->queuedBytes;
    pthread_mutex_unlock(&snd->poolLock);
    return pending;
}

// Caller holds opLock.
static void snd_close_locked(MrngSound *snd, bool drain) {
    if (snd->queue) {
        if (drain && snd->running && snd->bytesPerSecond) {
            // An asynchronous stop plays out the queued buffers first; wait for it to finish.
            const size_t pending = snd_pending(snd);
            size_t waitMs = pending * 1000 / snd->bytesPerSecond + 250;
            if (waitMs > SND_DRAIN_MAX_MS) waitMs = SND_DRAIN_MAX_MS;
            if (pending > 0 && AudioQueueStop(snd->queue, false) == noErr) {
                for (size_t waited = 0; waited < waitMs; waited += 10) {
                    UInt32 isRunning = 0;
                    UInt32 size = sizeof(isRunning);
                    if (AudioQueueGetProperty(snd->queue, kAudioQueueProperty_IsRunning,
                                              &isRunning, &size) != noErr || !isRunning)
                        break;
                    usleep(10 * 1000);
                }
            }
        }
        AudioQueueStop(snd->queue, true);
        AudioQueueDispose(snd->queue, true);   // frees every buffer this queue allocated
        snd->queue = NULL;
    }
    snd->running = false;
    snd->startFailed = false;
    pthread_mutex_lock(&snd->poolLock);
    snd->idleCount = 0;
    snd->allocated = 0;
    snd->queuedBytes = 0;
    snd->warnedFull = false;
    pthread_mutex_unlock(&snd->poolLock);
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

// 16-bit PCM, mono or stereo. Anything else the server offers (ADPCM, AAC, MP3...) rdpsnd
// decodes to 16-bit PCM itself before handing it to Play.
static BOOL snd_format_supported(rdpsndDevicePlugin *device, const AUDIO_FORMAT *format) {
    (void)device;
    return format && format->wFormatTag == WAVE_FORMAT_PCM && format->wBitsPerSample == 16 &&
           (format->nChannels == 1 || format->nChannels == 2) &&
           format->nSamplesPerSec >= 8000 && format->nSamplesPerSec <= 192000;
}

static BOOL snd_open(rdpsndDevicePlugin *device, const AUDIO_FORMAT *format, UINT32 latency) {
    (void)latency;
    MrngSound *snd = (MrngSound *)device;
    if (!snd || !snd_format_supported(device, format)) return FALSE;

    pthread_mutex_lock(&snd->opLock);
    snd_close_locked(snd, false);

    AudioStreamBasicDescription asbd = {0};
    asbd.mSampleRate = format->nSamplesPerSec;
    asbd.mFormatID = kAudioFormatLinearPCM;
    asbd.mFormatFlags = kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked;
    asbd.mChannelsPerFrame = format->nChannels;
    asbd.mBitsPerChannel = 16;
    asbd.mBytesPerFrame = 2u * format->nChannels;
    asbd.mFramesPerPacket = 1;
    asbd.mBytesPerPacket = asbd.mBytesPerFrame;

    // No run loop: the completion callback runs on one of the queue's own threads. The queue
    // plays on the system's default output and follows it when that changes.
    const OSStatus st = AudioQueueNewOutput(&asbd, snd_buffer_done, snd, NULL, NULL, 0, &snd->queue);
    if (st != noErr) {
        snd->queue = NULL;
        pthread_mutex_unlock(&snd->opLock);
        WLog_ERR(TAG, "AudioQueueNewOutput failed: %d", (int)st);
        return FALSE;
    }
    snd->bytesPerFrame = asbd.mBytesPerFrame;
    snd->bytesPerSecond = format->nSamplesPerSec * asbd.mBytesPerFrame;
    UInt32 bytes = snd->bytesPerSecond * SND_BUFFER_MS / 1000;
    if (bytes < 4096) bytes = 4096;
    snd->bufferBytes = bytes - bytes % snd->bytesPerFrame;
    snd_apply_volume_locked(snd);
    pthread_mutex_unlock(&snd->opLock);

    WLog_INFO(TAG, "playing %u Hz, %u channel(s)", (unsigned)format->nSamplesPerSec,
              (unsigned)format->nChannels);
    return TRUE;
}

// Returns how much audio is waiting to be heard, in milliseconds: rdpsnd adds it to the
// timestamp of its wave confirm, which is how the server learns the render latency.
static UINT snd_play(rdpsndDevicePlugin *device, const BYTE *data, size_t size) {
    MrngSound *snd = (MrngSound *)device;
    if (!snd || !data || size == 0) return 0;

    pthread_mutex_lock(&snd->opLock);
    if (!snd->queue || !snd->bytesPerFrame) {
        pthread_mutex_unlock(&snd->opLock);
        return 0;
    }
    const size_t frame = snd->bytesPerFrame;
    size -= size % frame;
    size_t offset = 0;
    while (offset < size) {
        AudioQueueBufferRef buf = NULL;
        bool fresh = false;
        pthread_mutex_lock(&snd->poolLock);
        if (snd->idleCount > 0) buf = snd->idle[--snd->idleCount];
        else if (snd->allocated < SND_MAX_BUFFERS) { snd->allocated++; fresh = true; }
        pthread_mutex_unlock(&snd->poolLock);
        if (fresh && AudioQueueAllocateBuffer(snd->queue, snd->bufferBytes, &buf) != noErr) {
            buf = NULL;
            pthread_mutex_lock(&snd->poolLock);
            snd->allocated--;
            pthread_mutex_unlock(&snd->poolLock);
        }
        if (!buf) {
            pthread_mutex_lock(&snd->poolLock);
            const bool warn = !snd->warnedFull;
            snd->warnedFull = true;
            pthread_mutex_unlock(&snd->poolLock);
            if (warn) WLog_WARN(TAG, "every sound buffer is queued, dropping audio");
            break;
        }
        size_t n = size - offset;
        const size_t capacity = buf->mAudioDataBytesCapacity - buf->mAudioDataBytesCapacity % frame;
        if (n > capacity) n = capacity;
        if (n == 0) {
            pthread_mutex_lock(&snd->poolLock);
            snd->idle[snd->idleCount++] = buf;
            pthread_mutex_unlock(&snd->poolLock);
            break;
        }
        memcpy(buf->mAudioData, data + offset, n);
        buf->mAudioDataByteSize = (UInt32)n;
        // Counted before it is queued: the callback can come back before EnqueueBuffer does.
        pthread_mutex_lock(&snd->poolLock);
        snd->queuedBytes += n;
        pthread_mutex_unlock(&snd->poolLock);
        if (AudioQueueEnqueueBuffer(snd->queue, buf, 0, NULL) != noErr) {
            pthread_mutex_lock(&snd->poolLock);
            snd->queuedBytes -= n;
            snd->idle[snd->idleCount++] = buf;
            pthread_mutex_unlock(&snd->poolLock);
            break;
        }
        offset += n;
    }
    if (!snd->running && offset > 0) {
        const OSStatus st = AudioQueueStart(snd->queue, NULL);
        if (st == noErr) {
            snd->running = true;
        } else if (!snd->startFailed) {
            snd->startFailed = true;
            WLog_ERR(TAG, "AudioQueueStart failed: %d", (int)st);
        }
    }
    const UINT latency = (UINT)(snd_pending(snd) * 1000 / snd->bytesPerSecond);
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
    snd_close_locked(snd, true);
    pthread_mutex_unlock(&snd->opLock);
}

static void snd_free(rdpsndDevicePlugin *device) {
    MrngSound *snd = (MrngSound *)device;
    if (!snd) return;
    pthread_mutex_lock(&snd->opLock);
    snd_close_locked(snd, false);       // the session is ending: no point playing out the rest
    pthread_mutex_unlock(&snd->opLock);
    pthread_mutex_destroy(&snd->opLock);
    pthread_mutex_destroy(&snd->poolLock);
    free(snd);
}

static UINT VCAPITYPE snd_entry(PFREERDP_RDPSND_DEVICE_ENTRY_POINTS ep) {
    if (!ep || !ep->pRegisterRdpsndDevice) return ERROR_INVALID_PARAMETER;
    MrngSound *snd = calloc(1, sizeof(*snd));
    if (!snd) return CHANNEL_RC_NO_MEMORY;
    pthread_mutex_init(&snd->opLock, NULL);
    pthread_mutex_init(&snd->poolLock, NULL);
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
