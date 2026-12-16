/*
 * Native HarmonyOS NEXT NAPI bridge for Cicada:
 * 1. On-device speaker voiceprints reusing upstream linux/native/voiceprint.c (WeSpeaker ResNet34-LM, CC BY 4.0)
 * 2. System internal playback audio capture via OH_AVScreenCapture (OH_ALL_PLAYBACK)
 * 3. Native media file decoding (M4A/MP3/AAC/MP4/FLAC/OGG -> 16 kHz mono Int16 PCM) via OH_AVSource + OH_AVDemuxer + OH_AudioCodec
 *
 * Licensed under the Apache License, Version 2.0.
 */

#include <napi/native_api.h>
#include <hilog/log.h>
#include <multimedia/player_framework/native_avscreen_capture.h>
#include <multimedia/player_framework/native_avscreen_capture_base.h>
#include <multimedia/player_framework/native_avscreen_capture_errors.h>
#include <multimedia/player_framework/native_avsource.h>
#include <multimedia/player_framework/native_avdemuxer.h>
#include <multimedia/player_framework/native_avcodec_audiocodec.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avformat.h>

#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#undef LOG_DOMAIN
#undef LOG_TAG
#define LOG_DOMAIN 0x3200
#define LOG_TAG "CicadaNative"

/* Upstream linux/native/voiceprint.c symbols */
extern void *cvp_load(const char *path);
extern int cvp_embed_s16(void *model, const int16_t *samples, int n, float *out, int threads);
extern int cvp_dims(void *model);
extern void cvp_free(void *model);

/* ============================================================================
 * 1. Voiceprint NAPI bindings (async worker to avoid blocking ArkTS/audio threads)
 * ============================================================================ */

static napi_value VoiceprintLoad(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, NULL, NULL);
    if (argc < 1) {
        napi_value zero;
        napi_create_int64(env, 0, &zero);
        return zero;
    }

    size_t len = 0;
    napi_get_value_string_utf8(env, args[0], NULL, 0, &len);
    char *path = (char *)malloc(len + 1);
    if (!path) {
        napi_value zero;
        napi_create_int64(env, 0, &zero);
        return zero;
    }
    napi_get_value_string_utf8(env, args[0], path, len + 1, &len);

    void *m = cvp_load(path);
    free(path);
    if (m && cvp_dims(m) != 256) {
        cvp_free(m);
        m = NULL;
    }

    napi_value res;
    napi_create_int64(env, (int64_t)(intptr_t)m, &res);
    return res;
}

static napi_value VoiceprintDims(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, NULL, NULL);
    int64_t handle = 0;
    if (argc >= 1) napi_get_value_int64(env, args[0], &handle);
    int dims = handle ? cvp_dims((void *)(intptr_t)handle) : 0;
    napi_value res;
    napi_create_int32(env, dims, &res);
    return res;
}

static napi_value VoiceprintFree(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1];
    napi_get_cb_info(env, info, &argc, args, NULL, NULL);
    int64_t handle = 0;
    if (argc >= 1) napi_get_value_int64(env, args[0], &handle);
    if (handle) cvp_free((void *)(intptr_t)handle);
    napi_value undef;
    napi_get_undefined(env, &undef);
    return undef;
}

typedef struct {
    napi_async_work work;
    napi_deferred deferred;
    void *model;
    int16_t *samples;
    int count;
    float out[256];
    int status;
} EmbedJob;

static void EmbedExecute(napi_env env, void *data) {
    EmbedJob *job = (EmbedJob *)data;
    if (!job->model || !job->samples || job->count <= 0) {
        job->status = -1;
        return;
    }
    job->status = cvp_embed_s16(job->model, job->samples, job->count, job->out, 0);
}

static void EmbedComplete(napi_env env, napi_status status, void *data) {
    EmbedJob *job = (EmbedJob *)data;
    napi_value result;
    if (status == napi_ok && job->status == 0) {
        void *buf = NULL;
        napi_value arrayBuf;
        if (napi_create_arraybuffer(env, 256 * sizeof(float), &buf, &arrayBuf) == napi_ok && buf) {
            memcpy(buf, job->out, 256 * sizeof(float));
            napi_create_typedarray(env, napi_float32_array, 256, arrayBuf, 0, &result);
        } else {
            napi_get_null(env, &result);
        }
    } else {
        napi_get_null(env, &result);
    }
    napi_resolve_deferred(env, job->deferred, result);
    napi_delete_async_work(env, job->work);
    free(job->samples);
    free(job);
}

static napi_value VoiceprintEmbedAsync(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, NULL, NULL);

    napi_deferred deferred;
    napi_value promise;
    napi_create_promise(env, &deferred, &promise);

    if (argc < 2) {
        napi_value nullVal;
        napi_get_null(env, &nullVal);
        napi_resolve_deferred(env, deferred, nullVal);
        return promise;
    }

    int64_t handle = 0;
    napi_get_value_int64(env, args[0], &handle);

    void *raw = NULL;
    size_t byteLen = 0;
    bool isTyped = false;
    napi_is_typedarray(env, args[1], &isTyped);
    if (isTyped) {
        napi_typedarray_type type;
        size_t length = 0;
        napi_value ab;
        size_t offset = 0;
        napi_get_typedarray_info(env, args[1], &type, &length, &raw, &ab, &offset);
        byteLen = length * sizeof(int16_t);
    } else {
        napi_get_arraybuffer_info(env, args[1], &raw, &byteLen);
    }

    int count = (int)(byteLen / sizeof(int16_t));
    if (!handle || !raw || count <= 0) {
        napi_value nullVal;
        napi_get_null(env, &nullVal);
        napi_resolve_deferred(env, deferred, nullVal);
        return promise;
    }

    EmbedJob *job = (EmbedJob *)calloc(1, sizeof(EmbedJob));
    if (!job) {
        napi_value nullVal;
        napi_get_null(env, &nullVal);
        napi_resolve_deferred(env, deferred, nullVal);
        return promise;
    }
    job->samples = (int16_t *)malloc((size_t)count * sizeof(int16_t));
    if (!job->samples) {
        free(job);
        napi_value nullVal;
        napi_get_null(env, &nullVal);
        napi_resolve_deferred(env, deferred, nullVal);
        return promise;
    }
    memcpy(job->samples, raw, (size_t)count * sizeof(int16_t));
    job->model = (void *)(intptr_t)handle;
    job->count = count;
    job->deferred = deferred;
    job->status = -1;

    napi_value workName;
    napi_create_string_utf8(env, "CicadaVoiceprintEmbed", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, NULL, workName, EmbedExecute, EmbedComplete, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

/* ============================================================================
 * 2. System Internal Audio Capture via OH_AVScreenCapture (OH_ALL_PLAYBACK)
 * ============================================================================ */

#define RING_CAP_SAMPLES (16000 * 8) /* 8 seconds ring buffer @ 16 kHz mono */

typedef struct {
    pthread_mutex_t lock;
    OH_AVScreenCapture *capture;
    OH_AVScreenCapture_ContentFilter *filter;
    int16_t ring[RING_CAP_SAMPLES];
    size_t readPos;
    size_t writePos;
    size_t count;
    int32_t lastState;
    int32_t lastError;
    int32_t srcRate;
    int32_t srcChannels;
    bool running;
} ScreenAudioCtx;

static ScreenAudioCtx g_screen = {
    .lock = PTHREAD_MUTEX_INITIALIZER,
    .capture = NULL,
    .filter = NULL,
    .readPos = 0,
    .writePos = 0,
    .count = 0,
    .lastState = -1,
    .lastError = 0,
    .srcRate = 16000,
    .srcChannels = 1,
    .running = false
};

static void RingPushMono16k(const int16_t *pcm, size_t frames, int channels, int sampleRate) {
    if (!pcm || frames == 0 || channels <= 0 || sampleRate <= 0) return;

    /* Downmix & resample to 16 kHz mono */
    double ratio = (double)sampleRate / 16000.0;
    size_t outFrames = (sampleRate == 16000) ? frames : (size_t)((double)frames / ratio);
    if (outFrames == 0) return;

    pthread_mutex_lock(&g_screen.lock);
    for (size_t i = 0; i < outFrames; i++) {
        size_t srcIdx = (sampleRate == 16000) ? i : (size_t)((double)i * ratio);
        if (srcIdx >= frames) srcIdx = frames - 1;
        int32_t sum = 0;
        for (int c = 0; c < channels; c++) {
            sum += pcm[srcIdx * (size_t)channels + (size_t)c];
        }
        int16_t sample = (int16_t)(sum / channels);
        g_screen.ring[g_screen.writePos] = sample;
        g_screen.writePos = (g_screen.writePos + 1) % RING_CAP_SAMPLES;
        if (g_screen.count < RING_CAP_SAMPLES) {
            g_screen.count++;
        } else {
            g_screen.readPos = (g_screen.readPos + 1) % RING_CAP_SAMPLES;
        }
    }
    pthread_mutex_unlock(&g_screen.lock);
}

static void OnScreenStateChange(struct OH_AVScreenCapture *capture,
                                OH_AVScreenCaptureStateCode stateCode,
                                void *userData) {
    pthread_mutex_lock(&g_screen.lock);
    g_screen.lastState = (int32_t)stateCode;
    if (stateCode == OH_SCREEN_CAPTURE_STATE_CANCELED ||
        stateCode == OH_SCREEN_CAPTURE_STATE_STOPPED_BY_USER ||
        stateCode == OH_SCREEN_CAPTURE_STATE_STOPPED_BY_CALL ||
        stateCode == OH_SCREEN_CAPTURE_STATE_INTERRUPTED_BY_OTHER) {
        g_screen.running = false;
    }
    pthread_mutex_unlock(&g_screen.lock);
    OH_LOG_INFO(LOG_APP, "AVScreenCapture state changed: %{public}d", (int)stateCode);
}

static void OnScreenError(OH_AVScreenCapture *capture, int32_t errorCode, void *userData) {
    pthread_mutex_lock(&g_screen.lock);
    g_screen.lastError = errorCode;
    g_screen.running = false;
    pthread_mutex_unlock(&g_screen.lock);
    OH_LOG_ERROR(LOG_APP, "AVScreenCapture error: %{public}d", errorCode);
}

static void OnScreenDataAvailable(OH_AVScreenCapture *capture,
                                  OH_AVBuffer *buffer,
                                  OH_AVScreenCaptureBufferType bufferType,
                                  int64_t timestamp,
                                  void *userData) {
    if (!buffer || bufferType != OH_SCREEN_CAPTURE_BUFFERTYPE_AUDIO_INNER) return;
    uint8_t *addr = OH_AVBuffer_GetAddr(buffer);
    OH_AVCodecBufferAttr attr;
    memset(&attr, 0, sizeof(attr));
    if (!addr || OH_AVBuffer_GetBufferAttr(buffer, &attr) != AV_ERR_OK || attr.size <= 0) return;

    int channels = g_screen.srcChannels > 0 ? g_screen.srcChannels : 2;
    int rate = g_screen.srcRate > 0 ? g_screen.srcRate : 48000;
    size_t frames = (size_t)attr.size / (sizeof(int16_t) * (size_t)channels);
    RingPushMono16k((const int16_t *)(addr + attr.offset), frames, channels, rate);
}

static void StopScreenCaptureLocked(void) {
    if (g_screen.capture) {
        OH_AVScreenCapture_StopScreenCapture(g_screen.capture);
        OH_AVScreenCapture_Release(g_screen.capture);
        g_screen.capture = NULL;
    }
    if (g_screen.filter) {
        OH_AVScreenCapture_ReleaseContentFilter(g_screen.filter);
        g_screen.filter = NULL;
    }
    g_screen.running = false;
}

static napi_value ScreenAudioStart(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, NULL, NULL);
    int32_t rate = 48000;
    int32_t channels = 2;
    if (argc >= 1) napi_get_value_int32(env, args[0], &rate);
    if (argc >= 2) napi_get_value_int32(env, args[1], &channels);

    pthread_mutex_lock(&g_screen.lock);
    StopScreenCaptureLocked();
    g_screen.readPos = 0;
    g_screen.writePos = 0;
    g_screen.count = 0;
    g_screen.lastState = -1;
    g_screen.lastError = 0;
    g_screen.srcRate = rate > 0 ? rate : 48000;
    g_screen.srcChannels = channels > 0 ? channels : 2;

    OH_AVScreenCapture *cap = OH_AVScreenCapture_Create();
    if (!cap) {
        pthread_mutex_unlock(&g_screen.lock);
        napi_value err;
        napi_create_int32(env, -1, &err);
        return err;
    }

    OH_AVScreenCaptureConfig cfg;
    memset(&cfg, 0, sizeof(cfg));
    cfg.captureMode = OH_CAPTURE_HOME_SCREEN;
    cfg.dataType = OH_ORIGINAL_STREAM;
    cfg.audioInfo.innerCapInfo.audioSampleRate = g_screen.srcRate;
    cfg.audioInfo.innerCapInfo.audioChannels = g_screen.srcChannels;
    cfg.audioInfo.innerCapInfo.audioSource = OH_ALL_PLAYBACK;
    cfg.audioInfo.micCapInfo.audioSampleRate = 16000;
    cfg.audioInfo.micCapInfo.audioChannels = 1;
    cfg.audioInfo.micCapInfo.audioSource = OH_MIC;
    /* videoFrameWidth=0 & videoFrameHeight=0 => audio-only capture per SDK header */
    cfg.videoInfo.videoCapInfo.videoFrameWidth = 0;
    cfg.videoInfo.videoCapInfo.videoFrameHeight = 0;

    OH_AVScreenCapture_SetStateCallback(cap, OnScreenStateChange, NULL);
    OH_AVScreenCapture_SetErrorCallback(cap, OnScreenError, NULL);
    OH_AVScreenCapture_SetDataCallback(cap, OnScreenDataAvailable, NULL);

    OH_AVScreenCapture_ContentFilter *filter = OH_AVScreenCapture_CreateContentFilter();
    if (filter) {
        OH_AVScreenCapture_ContentFilter_AddAudioContent(filter, OH_SCREEN_CAPTURE_CURRENT_APP_AUDIO);
        OH_AVScreenCapture_ExcludeContent(cap, filter);
    }

    OH_AVSCREEN_CAPTURE_ErrCode rc = OH_AVScreenCapture_Init(cap, cfg);
    if (rc == AV_SCREEN_CAPTURE_ERR_OK) {
        OH_AVScreenCapture_SetMicrophoneEnabled(cap, false);
        rc = OH_AVScreenCapture_StartScreenCapture(cap);
    }

    if (rc == AV_SCREEN_CAPTURE_ERR_OK) {
        g_screen.capture = cap;
        g_screen.filter = filter;
        g_screen.running = true;
    } else {
        OH_AVScreenCapture_Release(cap);
        if (filter) OH_AVScreenCapture_ReleaseContentFilter(filter);
        g_screen.lastError = (int32_t)rc;
    }
    pthread_mutex_unlock(&g_screen.lock);

    napi_value res;
    napi_create_int32(env, (int32_t)rc, &res);
    return res;
}

static napi_value ScreenAudioStop(napi_env env, napi_callback_info info) {
    pthread_mutex_lock(&g_screen.lock);
    StopScreenCaptureLocked();
    pthread_mutex_unlock(&g_screen.lock);
    napi_value undef;
    napi_get_undefined(env, &undef);
    return undef;
}

static napi_value ScreenAudioState(napi_env env, napi_callback_info info) {
    pthread_mutex_lock(&g_screen.lock);
    int32_t st = g_screen.lastState;
    int32_t err = g_screen.lastError;
    bool running = g_screen.running;
    pthread_mutex_unlock(&g_screen.lock);

    napi_value obj;
    napi_create_object(env, &obj);
    napi_value vState, vErr, vRun;
    napi_create_int32(env, st, &vState);
    napi_create_int32(env, err, &vErr);
    napi_get_boolean(env, running, &vRun);
    napi_set_named_property(env, obj, "state", vState);
    napi_set_named_property(env, obj, "error", vErr);
    napi_set_named_property(env, obj, "running", vRun);
    return obj;
}

static napi_value ScreenAudioDrain(napi_env env, napi_callback_info info) {
    pthread_mutex_lock(&g_screen.lock);
    size_t n = g_screen.count;
    void *dst = NULL;
    napi_value ab;
    if (napi_create_arraybuffer(env, n * sizeof(int16_t), &dst, &ab) != napi_ok) {
        pthread_mutex_unlock(&g_screen.lock);
        napi_create_arraybuffer(env, 0, &dst, &ab);
        return ab;
    }
    int16_t *out = (int16_t *)dst;
    for (size_t i = 0; i < n; i++) {
        out[i] = g_screen.ring[g_screen.readPos];
        g_screen.readPos = (g_screen.readPos + 1) % RING_CAP_SAMPLES;
    }
    g_screen.count = 0;
    pthread_mutex_unlock(&g_screen.lock);
    return ab;
}

/* ============================================================================
 * 3. Native Media File Decoder (M4A/MP3/AAC/MP4/FLAC -> 16 kHz mono Int16 PCM)
 * ============================================================================ */

typedef struct {
    OH_AVDemuxer *demuxer;
    uint32_t trackIndex;
    int32_t sampleRate;
    int32_t channels;
    int32_t sampleFormat;
    bool inputEos;
    bool outputEos;
    bool failed;
    pthread_mutex_t lock;
    pthread_cond_t doneCond;
    int16_t *pcm;
    size_t pcmLen;
    size_t pcmCap;
} DecodeState;

static void AppendDecodedSamples(DecodeState *st, const uint8_t *data, size_t size) {
    if (!data || size == 0 || st->channels <= 0 || st->sampleRate <= 0) return;

    /* Default OH_AudioCodec output is SAMPLE_S16LE (1) or SAMPLE_F32LE (3) */
    bool isFloat = (st->sampleFormat == 3);
    size_t sampleBytes = isFloat ? sizeof(float) : sizeof(int16_t);
    size_t frames = size / (sampleBytes * (size_t)st->channels);
    if (frames == 0) return;

    double ratio = (double)st->sampleRate / 16000.0;
    size_t outFrames = (st->sampleRate == 16000) ? frames : (size_t)((double)frames / ratio);
    if (outFrames == 0) return;

    if (st->pcmLen + outFrames > st->pcmCap) {
        size_t newCap = st->pcmCap == 0 ? (outFrames + 65536) : st->pcmCap * 2;
        while (newCap < st->pcmLen + outFrames) newCap *= 2;
        /* Cap at 3 hours of 16 kHz mono (~345 MB) to avoid runaway OOM */
        if (newCap > (size_t)16000 * 3600 * 3) return;
        int16_t *grown = (int16_t *)realloc(st->pcm, newCap * sizeof(int16_t));
        if (!grown) return;
        st->pcm = grown;
        st->pcmCap = newCap;
    }

    for (size_t i = 0; i < outFrames; i++) {
        size_t idx = (st->sampleRate == 16000) ? i : (size_t)((double)i * ratio);
        if (idx >= frames) idx = frames - 1;
        double sum = 0.0;
        if (isFloat) {
            const float *fp = (const float *)data;
            for (int c = 0; c < st->channels; c++) {
                double v = (double)fp[idx * (size_t)st->channels + (size_t)c] * 32767.0;
                if (v > 32767.0) v = 32767.0;
                if (v < -32768.0) v = -32768.0;
                sum += v;
            }
        } else {
            const int16_t *sp = (const int16_t *)data;
            for (int c = 0; c < st->channels; c++) {
                sum += (double)sp[idx * (size_t)st->channels + (size_t)c];
            }
        }
        st->pcm[st->pcmLen++] = (int16_t)(sum / st->channels);
    }
}

static void OnCodecError(OH_AVCodec *codec, int32_t errorCode, void *userData) {
    DecodeState *st = (DecodeState *)userData;
    pthread_mutex_lock(&st->lock);
    st->failed = true;
    st->outputEos = true;
    pthread_cond_signal(&st->doneCond);
    pthread_mutex_unlock(&st->lock);
}

static void OnCodecStreamChanged(OH_AVCodec *codec, OH_AVFormat *format, void *userData) {
    DecodeState *st = (DecodeState *)userData;
    int32_t sr = 0, ch = 0, fmt = 1;
    if (OH_AVFormat_GetIntValue(format, OH_MD_KEY_AUD_SAMPLE_RATE, &sr) && sr > 0) st->sampleRate = sr;
    if (OH_AVFormat_GetIntValue(format, OH_MD_KEY_AUD_CHANNEL_COUNT, &ch) && ch > 0) st->channels = ch;
    if (OH_AVFormat_GetIntValue(format, OH_MD_KEY_AUDIO_SAMPLE_FORMAT, &fmt)) st->sampleFormat = fmt;
}

static void OnCodecNeedInput(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData) {
    DecodeState *st = (DecodeState *)userData;
    if (st->inputEos) return;
    OH_AVErrCode rc = OH_AVDemuxer_ReadSampleBuffer(st->demuxer, st->trackIndex, buffer);
    OH_AVCodecBufferAttr attr;
    memset(&attr, 0, sizeof(attr));
    OH_AVBuffer_GetBufferAttr(buffer, &attr);
    if (rc != AV_ERR_OK || (attr.flags & AVCODEC_BUFFER_FLAGS_EOS)) {
        attr.size = 0;
        attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
        OH_AVBuffer_SetBufferAttr(buffer, &attr);
        st->inputEos = true;
    }
    OH_AudioCodec_PushInputBuffer(codec, index);
}

static void OnCodecNewOutput(OH_AVCodec *codec, uint32_t index, OH_AVBuffer *buffer, void *userData) {
    DecodeState *st = (DecodeState *)userData;
    OH_AVCodecBufferAttr attr;
    memset(&attr, 0, sizeof(attr));
    OH_AVBuffer_GetBufferAttr(buffer, &attr);
    if (attr.size > 0) {
        uint8_t *addr = OH_AVBuffer_GetAddr(buffer);
        if (addr) AppendDecodedSamples(st, addr + attr.offset, (size_t)attr.size);
    }
    OH_AudioCodec_FreeOutputBuffer(codec, index);
    if (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) {
        pthread_mutex_lock(&st->lock);
        st->outputEos = true;
        pthread_cond_signal(&st->doneCond);
        pthread_mutex_unlock(&st->lock);
    }
}

typedef struct {
    napi_async_work work;
    napi_deferred deferred;
    int32_t fd;
    int64_t fileSize;
    int16_t *pcm;
    size_t pcmLen;
    bool ok;
} DecodeJob;

static void DecodeExecute(napi_env env, void *data) {
    DecodeJob *job = (DecodeJob *)data;
    OH_AVSource *source = OH_AVSource_CreateWithFD(job->fd, 0, job->fileSize);
    if (!source) return;

    OH_AVFormat *srcFmt = OH_AVSource_GetSourceFormat(source);
    int32_t trackCount = 0;
    if (srcFmt) {
        OH_AVFormat_GetIntValue(srcFmt, OH_MD_KEY_TRACK_COUNT, &trackCount);
        OH_AVFormat_Destroy(srcFmt);
    }

    int32_t audioTrack = -1;
    OH_AVFormat *trackFmt = NULL;
    const char *mime = NULL;
    for (int32_t i = 0; i < trackCount; i++) {
        OH_AVFormat *f = OH_AVSource_GetTrackFormat(source, (uint32_t)i);
        if (!f) continue;
        int32_t trackType = -1;
        OH_AVFormat_GetIntValue(f, OH_MD_KEY_TRACK_TYPE, &trackType);
        if (trackType == MEDIA_TYPE_AUD) {
            audioTrack = i;
            trackFmt = f;
            OH_AVFormat_GetStringValue(f, OH_MD_KEY_CODEC_MIME, &mime);
            break;
        }
        OH_AVFormat_Destroy(f);
    }

    if (audioTrack < 0 || !trackFmt || !mime) {
        if (trackFmt) OH_AVFormat_Destroy(trackFmt);
        OH_AVSource_Destroy(source);
        return;
    }

    OH_AVDemuxer *demuxer = OH_AVDemuxer_CreateWithSource(source);
    OH_AVCodec *codec = OH_AudioCodec_CreateByMime(mime, false);
    if (!demuxer || !codec) {
        if (codec) OH_AudioCodec_Destroy(codec);
        if (demuxer) OH_AVDemuxer_Destroy(demuxer);
        OH_AVFormat_Destroy(trackFmt);
        OH_AVSource_Destroy(source);
        return;
    }

    DecodeState st;
    memset(&st, 0, sizeof(st));
    st.demuxer = demuxer;
    st.trackIndex = (uint32_t)audioTrack;
    st.sampleRate = 16000;
    st.channels = 1;
    st.sampleFormat = 1; /* SAMPLE_S16LE */
    OH_AVFormat_GetIntValue(trackFmt, OH_MD_KEY_AUD_SAMPLE_RATE, &st.sampleRate);
    OH_AVFormat_GetIntValue(trackFmt, OH_MD_KEY_AUD_CHANNEL_COUNT, &st.channels);
    pthread_mutex_init(&st.lock, NULL);
    pthread_cond_init(&st.doneCond, NULL);

    OH_AVDemuxer_SelectTrackByID(demuxer, (uint32_t)audioTrack);
    OH_AVFormat_SetIntValue(trackFmt, OH_MD_KEY_AUDIO_SAMPLE_FORMAT, 1);

    OH_AVCodecCallback cb = { OnCodecError, OnCodecStreamChanged, OnCodecNeedInput, OnCodecNewOutput };
    if (OH_AudioCodec_RegisterCallback(codec, cb, &st) == AV_ERR_OK &&
        OH_AudioCodec_Configure(codec, trackFmt) == AV_ERR_OK &&
        OH_AudioCodec_Prepare(codec) == AV_ERR_OK &&
        OH_AudioCodec_Start(codec) == AV_ERR_OK) {
        pthread_mutex_lock(&st.lock);
        while (!st.outputEos) {
            pthread_cond_wait(&st.doneCond, &st.lock);
        }
        pthread_mutex_unlock(&st.lock);
        OH_AudioCodec_Stop(codec);
        if (!st.failed && st.pcmLen > 0) {
            job->pcm = st.pcm;
            job->pcmLen = st.pcmLen;
            job->ok = true;
            st.pcm = NULL;
        }
    }

    free(st.pcm);
    pthread_cond_destroy(&st.doneCond);
    pthread_mutex_destroy(&st.lock);
    OH_AudioCodec_Destroy(codec);
    OH_AVDemuxer_Destroy(demuxer);
    OH_AVFormat_Destroy(trackFmt);
    OH_AVSource_Destroy(source);
}

static void DecodeComplete(napi_env env, napi_status status, void *data) {
    DecodeJob *job = (DecodeJob *)data;
    napi_value result;
    if (status == napi_ok && job->ok && job->pcm && job->pcmLen > 0) {
        void *dst = NULL;
        napi_value ab;
        if (napi_create_arraybuffer(env, job->pcmLen * sizeof(int16_t), &dst, &ab) == napi_ok && dst) {
            memcpy(dst, job->pcm, job->pcmLen * sizeof(int16_t));
            result = ab;
        } else {
            napi_create_arraybuffer(env, 0, &dst, &result);
        }
    } else {
        void *dst = NULL;
        napi_create_arraybuffer(env, 0, &dst, &result);
    }
    napi_resolve_deferred(env, job->deferred, result);
    napi_delete_async_work(env, job->work);
    free(job->pcm);
    free(job);
}

static napi_value DecodeAudioFileToPcm16k(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value args[2];
    napi_get_cb_info(env, info, &argc, args, NULL, NULL);

    napi_deferred deferred;
    napi_value promise;
    napi_create_promise(env, &deferred, &promise);

    if (argc < 2) {
        void *dst = NULL;
        napi_value ab;
        napi_create_arraybuffer(env, 0, &dst, &ab);
        napi_resolve_deferred(env, deferred, ab);
        return promise;
    }

    int32_t fd = -1;
    int64_t fileSize = 0;
    napi_get_value_int32(env, args[0], &fd);
    napi_get_value_int64(env, args[1], &fileSize);

    DecodeJob *job = (DecodeJob *)calloc(1, sizeof(DecodeJob));
    if (!job || fd < 0 || fileSize <= 0) {
        free(job);
        void *dst = NULL;
        napi_value ab;
        napi_create_arraybuffer(env, 0, &dst, &ab);
        napi_resolve_deferred(env, deferred, ab);
        return promise;
    }
    job->fd = fd;
    job->fileSize = fileSize;
    job->deferred = deferred;

    napi_value workName;
    napi_create_string_utf8(env, "CicadaDecodeAudio", NAPI_AUTO_LENGTH, &workName);
    napi_create_async_work(env, NULL, workName, DecodeExecute, DecodeComplete, job, &job->work);
    napi_queue_async_work(env, job->work);
    return promise;
}

/* ============================================================================
 * Module Registration
 * ============================================================================ */

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        { "voiceprintLoad", NULL, VoiceprintLoad, NULL, NULL, NULL, napi_default, NULL },
        { "voiceprintDims", NULL, VoiceprintDims, NULL, NULL, NULL, napi_default, NULL },
        { "voiceprintFree", NULL, VoiceprintFree, NULL, NULL, NULL, napi_default, NULL },
        { "voiceprintEmbedAsync", NULL, VoiceprintEmbedAsync, NULL, NULL, NULL, napi_default, NULL },
        { "screenAudioStart", NULL, ScreenAudioStart, NULL, NULL, NULL, napi_default, NULL },
        { "screenAudioStop", NULL, ScreenAudioStop, NULL, NULL, NULL, napi_default, NULL },
        { "screenAudioState", NULL, ScreenAudioState, NULL, NULL, NULL, napi_default, NULL },
        { "screenAudioDrain", NULL, ScreenAudioDrain, NULL, NULL, NULL, napi_default, NULL },
        { "decodeAudioFileToPcm16k", NULL, DecodeAudioFileToPcm16k, NULL, NULL, NULL, napi_default, NULL }
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module cicadaModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = NULL,
    .nm_register_func = Init,
    .nm_modname = "cicada_native",
    .nm_priv = ((void *)0),
    .reserved = { 0 },
};

__attribute__((constructor)) void RegisterCicadaNativeModule(void) {
    napi_module_register(&cicadaModule);
}
