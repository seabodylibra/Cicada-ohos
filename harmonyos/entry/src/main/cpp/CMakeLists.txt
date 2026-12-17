cmake_minimum_required(VERSION 3.16)
project(cicada_native C)

set(CMAKE_C_STANDARD 11)
set(CMAKE_C_STANDARD_REQUIRED ON)

# Reuse upstream Linux/Android WeSpeaker ResNet34-LM C inference engine directly (never fork/copy)
get_filename_component(CICADA_REPO_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../../../.." ABSOLUTE)
set(VOICEPRINT_C "${CICADA_REPO_ROOT}/linux/native/voiceprint.c")

if(NOT EXISTS "${VOICEPRINT_C}")
    message(FATAL_ERROR "Upstream voiceprint.c not found at ${VOICEPRINT_C}")
endif()

add_library(cicada_native SHARED
    cicada_napi.c
    aac.c
    ${VOICEPRINT_C}
)

target_compile_options(cicada_native PRIVATE -O3 -Wall -Wextra -Wno-unused-parameter)

target_link_libraries(cicada_native PUBLIC
    libace_napi.z.so
    libhilog_ndk.z.so
    libnative_avscreen_capture.so
    libnative_media_avsource.so
    libnative_media_avdemuxer.so
    libnative_media_avmuxer.so
    libnative_media_acodec.so
    libnative_media_codecbase.so
    libnative_media_core.so
    m
    pthread
)
