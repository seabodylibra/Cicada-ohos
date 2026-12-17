#pragma once
#include <napi/native_api.h>
#include <stdint.h>

static inline uint8_t *pcmData(napi_env env, napi_value arg, size_t *bytes) {
    napi_typedarray_type type;
    napi_value buffer, byteLength, byteOffset;
    uint32_t size, offset;
    void *base = NULL;
    size_t capacity = 0;
    if (napi_get_typedarray_info(env, arg, &type, NULL, NULL, &buffer, NULL) != napi_ok ||
        type != napi_int16_array ||
        napi_get_named_property(env, arg, "byteLength", &byteLength) != napi_ok ||
        napi_get_named_property(env, arg, "byteOffset", &byteOffset) != napi_ok ||
        napi_get_value_uint32(env, byteLength, &size) != napi_ok ||
        napi_get_value_uint32(env, byteOffset, &offset) != napi_ok ||
        napi_get_arraybuffer_info(env, buffer, &base, &capacity) != napi_ok ||
        !base || !size || (size | offset) % 2 || offset > capacity || size > capacity - offset) return NULL;
    *bytes = size;
    return (uint8_t *)base + offset;
}
