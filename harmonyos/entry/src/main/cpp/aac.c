#include <multimedia/player_framework/native_avcodec_audiocodec.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avmuxer.h>
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avformat.h>
#include <multimedia/native_audio_channel_layout.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <errno.h>
#include <stdio.h>

enum { RATE = 16000, FRAME_BYTES = 2048, QUEUE_BYTES = 256 * 1024, SLOTS = 32 };

typedef struct {
    uint32_t id;
    OH_AVBuffer *buf;
} Slot;

typedef struct {
    Slot items[SLOTS];
    unsigned head, count;
} Slots;

typedef struct {
    OH_AVCodec *codec;
    pthread_mutex_t lock;
    pthread_cond_t changed;
    pthread_t thread;
    Slots in, out;
    uint8_t *pcm, *encoded;
    size_t capacity, head, used, length, allocated;
    int64_t fed, frames;
    int fd;
    bool closing, failed, complete, started;
} Aac;

static void codecError(OH_AVCodec *codec, int32_t code, void *ctx) {
    Aac *a = ctx;
    pthread_mutex_lock(&a->lock);
    a->failed = true;
    pthread_cond_signal(&a->changed);
    pthread_mutex_unlock(&a->lock);
}

static void formatChanged(OH_AVCodec *codec, OH_AVFormat *format, void *ctx) {}

static void offer(Aac *a, Slots *q, uint32_t id, OH_AVBuffer *buf) {
    pthread_mutex_lock(&a->lock);
    if (!buf || q->count == SLOTS) a->failed = true;
    else q->items[(q->head + q->count++) % SLOTS] = (Slot){ id, buf };
    pthread_cond_signal(&a->changed);
    pthread_mutex_unlock(&a->lock);
}

static void inputReady(OH_AVCodec *codec, uint32_t id, OH_AVBuffer *buf, void *ctx) {
    offer(ctx, &((Aac *)ctx)->in, id, buf);
}

static void outputReady(OH_AVCodec *codec, uint32_t id, OH_AVBuffer *buf, void *ctx) {
    offer(ctx, &((Aac *)ctx)->out, id, buf);
}

static Slot take(Slots *q) {
    Slot s = q->items[q->head];
    q->head = (q->head + 1) % SLOTS;
    q->count--;
    return s;
}

static void closeCodec(Aac *a) {
    if (a->codec) {
        if (a->started) OH_AudioCodec_Stop(a->codec);
        OH_AudioCodec_Destroy(a->codec);
        a->codec = NULL;
    }
}

static void destroyEncoder(Aac *a) {
    if (!a) return;
    closeCodec(a);
    if (a->fd >= 0) close(a->fd);
    pthread_cond_destroy(&a->changed);
    pthread_mutex_destroy(&a->lock);
    free(a->pcm);
    free(a->encoded);
    free(a);
}

static OH_AVFormat *audioFormat(int bitrate) {
    OH_AVFormat *fmt = OH_AVFormat_CreateAudioFormat(OH_AVCODEC_MIMETYPE_AUDIO_AAC, RATE, 1);
    if (fmt) OH_AVFormat_SetLongValue(fmt, OH_MD_KEY_BITRATE, bitrate);
    return fmt;
}

static bool startEncoder(Aac *a) {
    a->codec = OH_AudioCodec_CreateByMime(OH_AVCODEC_MIMETYPE_AUDIO_AAC, true);
    if (!a->codec) return false;
    OH_AVFormat *fmt = audioFormat(a->fd < 0 ? 24000 : 32000);
    if (!fmt) return false;
    OH_AVFormat_SetIntValue(fmt, OH_MD_KEY_AUDIO_SAMPLE_FORMAT, SAMPLE_S16LE);
    OH_AVFormat_SetLongValue(fmt, OH_MD_KEY_CHANNEL_LAYOUT, CH_LAYOUT_MONO);
    OH_AVCodecCallback cb = {codecError, formatChanged, inputReady, outputReady};
    a->started = OH_AudioCodec_RegisterCallback(a->codec, cb, a) == AV_ERR_OK &&
        OH_AudioCodec_Configure(a->codec, fmt) == AV_ERR_OK &&
        OH_AudioCodec_Prepare(a->codec) == AV_ERR_OK &&
        OH_AudioCodec_Start(a->codec) == AV_ERR_OK;
    OH_AVFormat_Destroy(fmt);
    return a->started;
}

static Aac *allocateEncoder(size_t capacity) {
    Aac *a = calloc(1, sizeof(*a));
    if (!a) return NULL;
    a->fd = -1;
    a->capacity = capacity;
    a->pcm = malloc(capacity);
    if (!a->pcm) { free(a); return NULL; }
    pthread_mutex_init(&a->lock, NULL);
    pthread_cond_init(&a->changed, NULL);
    return a;
}

static int frameLength(const uint8_t *p) {
    if (p[0] != 0xff || (p[1] & 0xf6) != 0xf0 || (p[2] & 0xfd) != 0x60 ||
        (p[3] >> 6) != 1 || (p[6] & 3)) return -1;
    return ((p[3] & 3) << 11) | (p[4] << 3) | (p[5] >> 5);
}

static bool appendFrames(Aac *a, const uint8_t *p, size_t n) {
    for (size_t pos = 0; pos < n;) {
        if (n - pos < 7) return false;
        int size = frameLength(p + pos);
        if (size <= 7 || (size_t)size > n - pos) return false;
        pos += size;
        a->frames++;
    }
    if (a->fd >= 0) {
        while (n) {
            ssize_t written = write(a->fd, p, n);
            if (written < 0 && errno == EINTR) continue;
            if (written <= 0) return false;
            n -= written;
            p += written;
        }
    } else {
        if (a->length + n > a->allocated) {
            size_t cap = (a->length + n) * 2;
            uint8_t *next = realloc(a->encoded, cap);
            if (!next) return false;
            a->encoded = next;
            a->allocated = cap;
        }
        memcpy(a->encoded + a->length, p, n);
        a->length += n;
    }
    return true;
}

static bool drain(Aac *a, Slot s, bool *eos) {
    OH_AVCodecBufferAttr attr = {0};
    bool ok = OH_AVBuffer_GetBufferAttr(s.buf, &attr) == AV_ERR_OK;
    if (ok && attr.size > 0 && !(attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA)) {
        uint8_t *addr = OH_AVBuffer_GetAddr(s.buf);
        ok = addr && attr.offset >= 0 && attr.offset <= OH_AVBuffer_GetCapacity(s.buf) - attr.size &&
            appendFrames(a, addr + attr.offset, attr.size);
    }
    *eos = (attr.flags & AVCODEC_BUFFER_FLAGS_EOS) != 0;
    return OH_AudioCodec_FreeOutputBuffer(a->codec, s.id) == AV_ERR_OK && ok;
}

static bool enqueuePcm(Aac *a, const uint8_t *src, size_t n) {
    pthread_mutex_lock(&a->lock);
    if (n > a->capacity - a->used || a->closing) a->failed = true;
    if (!a->failed) {
        size_t pos = (a->head + a->used) % a->capacity;
        size_t first = n < a->capacity - pos ? n : a->capacity - pos;
        memcpy(a->pcm + pos, src, first);
        memcpy(a->pcm, src + first, n - first);
        a->used += n;
    }
    bool ok = !a->failed;
    if (!ok || a->used >= FRAME_BYTES) pthread_cond_signal(&a->changed);
    pthread_mutex_unlock(&a->lock);
    return ok;
}

static void finishInput(Aac *a) {
    pthread_mutex_lock(&a->lock);
    a->closing = true;
    pthread_cond_signal(&a->changed);
    pthread_mutex_unlock(&a->lock);
}

static void *encodeLoop(void *ctx) {
    Aac *a = ctx;
    bool sent = false, eos = false;
    pthread_mutex_lock(&a->lock);
    while (!eos && !a->failed) {
        if (a->out.count) {
            Slot s = take(&a->out);
            pthread_mutex_unlock(&a->lock);
            bool ok = drain(a, s, &eos);
            pthread_mutex_lock(&a->lock);
            if (!ok) a->failed = true;
        } else if (!sent && a->in.count && (a->used >= FRAME_BYTES || a->closing)) {
            Slot s = take(&a->in);
            size_t n = a->used < FRAME_BYTES ? a->used : FRAME_BYTES;
            uint8_t *dst = OH_AVBuffer_GetAddr(s.buf);
            if (!dst || OH_AVBuffer_GetCapacity(s.buf) < FRAME_BYTES) { a->failed = true; break; }
            OH_AVCodecBufferAttr attr = {0};
            attr.pts = a->fed * 1000000 / RATE;
            if (n) {
                size_t first = n < a->capacity - a->head ? n : a->capacity - a->head;
                memcpy(dst, a->pcm + a->head, first);
                memcpy(dst + first, a->pcm, n - first);
                if (n < FRAME_BYTES) memset(dst + n, 0, FRAME_BYTES - n);
                attr.size = FRAME_BYTES;
                a->head = (a->head + n) % a->capacity;
                a->used -= n;
                a->fed += FRAME_BYTES / 2;
            } else {
                sent = true;
                attr.flags = AVCODEC_BUFFER_FLAGS_EOS;
            }
            pthread_mutex_unlock(&a->lock);
            bool ok = OH_AVBuffer_SetBufferAttr(s.buf, &attr) == AV_ERR_OK &&
                OH_AudioCodec_PushInputBuffer(a->codec, s.id) == AV_ERR_OK;
            pthread_mutex_lock(&a->lock);
            if (!ok) a->failed = true;
        } else if (!a->closing && a->used < FRAME_BYTES) {
            pthread_cond_wait(&a->changed, &a->lock);
        } else {
            struct timespec until;
            clock_gettime(CLOCK_REALTIME, &until);
            until.tv_sec += 4;
            if (pthread_cond_timedwait(&a->changed, &a->lock, &until) == ETIMEDOUT) a->failed = true;
        }
    }
    a->complete = !a->failed && sent && eos && a->fed > 0 && a->frames * 1024 >= a->fed;
    pthread_mutex_unlock(&a->lock);
    return NULL;
}

static bool muxFrames(Aac *a, int fd) {
    if (fsync(a->fd) != 0 || lseek(a->fd, 0, SEEK_SET) != 0) return false;
    int copy = dup(a->fd);
    if (copy < 0) return false;
    FILE *in = fdopen(copy, "rb");
    if (!in) { close(copy); return false; }
    OH_AVMuxer *mux = OH_AVMuxer_Create(fd, AV_OUTPUT_FORMAT_M4A);
    OH_AVFormat *fmt = audioFormat(32000);
    OH_AVBuffer *buf = OH_AVBuffer_Create(8192);
    uint8_t *dst = buf ? OH_AVBuffer_GetAddr(buf) : NULL;
    int32_t track = -1;
    const uint8_t asc[] = {0x14, 0x08};
    bool started = mux && fmt && dst && OH_AVFormat_SetBuffer(fmt, OH_MD_KEY_CODEC_CONFIG, asc, sizeof(asc)) &&
        OH_AVMuxer_AddTrack(mux, &track, fmt) == AV_ERR_OK && OH_AVMuxer_Start(mux) == AV_ERR_OK;
    bool ok = started;
    for (int64_t i = 0; ok && i < a->frames; ++i) {
        uint8_t h[7];
        if (fread(h, 1, 7, in) != 7) { ok = false; break; }
        int crc = (h[1] & 1) ? 0 : 2;
        int size = frameLength(h) - 7 - crc;
        if (size <= 0 || (crc && fread(dst, 1, 2, in) != 2) || fread(dst, 1, size, in) != (size_t)size) {
            ok = false;
            break;
        }
        OH_AVCodecBufferAttr attr = {0};
        attr.size = size;
        attr.pts = i * 1024 * 1000000 / RATE;
        attr.flags = AVCODEC_BUFFER_FLAGS_SYNC_FRAME;
        ok = OH_AVBuffer_SetBufferAttr(buf, &attr) == AV_ERR_OK &&
            OH_AVMuxer_WriteSampleBuffer(mux, track, buf) == AV_ERR_OK;
    }
    if (started && OH_AVMuxer_Stop(mux) != AV_ERR_OK) ok = false;
    if (mux) OH_AVMuxer_Destroy(mux);
    if (fmt) OH_AVFormat_Destroy(fmt);
    if (buf) OH_AVBuffer_Destroy(buf);
    fclose(in);
    return ok && fsync(fd) == 0;
}

#include <napi/native_api.h>

typedef struct {
    Aac *session;
} Recorder;

typedef struct {
    napi_async_work work;
    napi_deferred deferred;
    Aac *a;
    bool local;
    int dest;
    int result;
} Job;

static void runJob(napi_env env, void *ctx) {
    Job *job = ctx;
    Aac *a = job->a;
    if (job->local) {
        pthread_join(a->thread, NULL);
        if (a->complete) job->result = job->dest >= 0 && muxFrames(a, job->dest) ? 2 : 1;
    } else if (startEncoder(a)) {
        encodeLoop(a);
    }
    closeCodec(a);
}

static void completeJob(napi_env env, napi_status status, void *ctx) {
    Job *job = ctx;
    Aac *a = job->a;
    napi_value result;
    napi_get_null(env, &result);
    if (job->local) {
        if (status != napi_ok) pthread_join(a->thread, NULL);
        napi_create_int32(env, job->result, &result);
    } else if (status == napi_ok && a->complete && a->length) {
        void *dst = NULL;
        if (napi_create_arraybuffer(env, a->length, &dst, &result) == napi_ok) memcpy(dst, a->encoded, a->length);
    }
    if (job->dest >= 0) close(job->dest);
    destroyEncoder(a);
    napi_resolve_deferred(env, job->deferred, result);
    if (job->work) napi_delete_async_work(env, job->work);
    free(job);
}

static napi_value schedule(napi_env env, Aac *a, bool local, int dest) {
    Job *job = calloc(1, sizeof(*job));
    napi_value promise, name;
    if (!job || napi_create_promise(env, &job->deferred, &promise) != napi_ok) {
        if (local) pthread_join(a->thread, NULL);
        destroyEncoder(a);
        free(job);
        napi_throw_error(env, NULL, "AAC scheduling failed");
        return NULL;
    }
    job->a = a;
    job->local = local;
    job->dest = dest < 0 ? -1 : dup(dest);
    napi_create_string_utf8(env, "CicadaAAC", NAPI_AUTO_LENGTH, &name);
    if (napi_create_async_work(env, NULL, name, runJob, completeJob, job, &job->work) != napi_ok ||
        napi_queue_async_work(env, job->work) != napi_ok) completeJob(env, napi_generic_failure, job);
    return promise;
}

#include "pcm_view.h"

static napi_value encodeClip(napi_env env, napi_callback_info info) {
    size_t n = 1, bytes;
    napi_value arg;
    napi_get_cb_info(env, info, &n, &arg, NULL, NULL);
    uint8_t *src = n ? pcmData(env, arg, &bytes) : NULL;
    Aac *a = src ? allocateEncoder(bytes) : NULL;
    if (!a) { napi_throw_error(env, NULL, "AAC input unavailable"); return NULL; }
    memcpy(a->pcm, src, bytes);
    a->used = bytes;
    a->closing = true;
    return schedule(env, a, false, -1);
}

static void releaseRecorder(napi_env env, void *data, void *hint) {
    Recorder *r = data;
    if (!r) return;
    if (r->session) {
        finishInput(r->session);
        pthread_join(r->session->thread, NULL);
        destroyEncoder(r->session);
    }
    free(r);
}

static napi_value openRecorder(napi_env env, napi_callback_info info) {
    size_t n = 1;
    napi_value arg, result;
    napi_get_cb_info(env, info, &n, &arg, NULL, NULL);
    int32_t fd = -1;
    if (n) napi_get_value_int32(env, arg, &fd);
    Recorder *r = calloc(1, sizeof(*r));
    Aac *a = r && fd >= 0 ? allocateEncoder(QUEUE_BYTES) : NULL;
    if (!a || (a->fd = dup(fd)) < 0 || !startEncoder(a) || pthread_create(&a->thread, NULL, encodeLoop, a)) {
        destroyEncoder(a);
        free(r);
        napi_get_null(env, &result);
    } else {
        r->session = a;
        if (napi_create_external(env, r, releaseRecorder, NULL, &result) != napi_ok) {
            releaseRecorder(env, r, NULL);
            napi_get_null(env, &result);
        }
    }
    return result;
}

static napi_value recorderCall(napi_env env, napi_callback_info info) {
    size_t n = 2, bytes;
    napi_value args[2], result;
    void *mode = NULL, *handle = NULL;
    napi_get_cb_info(env, info, &n, args, NULL, &mode);
    if (n == 2) napi_get_value_external(env, args[0], &handle);
    Recorder *r = handle;
    if (!r || !r->session) { napi_throw_error(env, NULL, "AAC recorder closed"); return NULL; }
    Aac *a = r->session;
    if (mode) {
        int32_t fd = -1;
        napi_get_value_int32(env, args[1], &fd);
        r->session = NULL;
        finishInput(a);
        return schedule(env, a, true, fd);
    }
    uint8_t *src = pcmData(env, args[1], &bytes);
    napi_get_boolean(env, src && enqueuePcm(a, src, bytes), &result);
    return result;
}

void RegisterAac(napi_env env, napi_value exports) {
    static int finish;
    napi_property_descriptor desc[] = {
        {"encodeAac", NULL, encodeClip, NULL, NULL, NULL, napi_default, NULL},
        {"openAac", NULL, openRecorder, NULL, NULL, NULL, napi_default, NULL},
        {"writeAac", NULL, recorderCall, NULL, NULL, NULL, napi_default, NULL},
        {"finishAac", NULL, recorderCall, NULL, NULL, NULL, napi_default, &finish}
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
}
