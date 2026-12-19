cmake_minimum_required(VERSION 3.22)
project(cactus_engine LANGUAGES CXX)

# Keep the exact official engine source pinned. The archive is verified by
# SHA256 whether it comes from a local path or the fixed codeload URL.
set(CACTUS_ENGINE_COMMIT "40a7123b0788f5b38c5fe0daa0d909b4286fe773")
set(CACTUS_ENGINE_SHA256 "c69b856accf905381d725500e031f0618355dfc4a542d23a931fc16f6d712ffd")
set(CACTUS_ENGINE_VERSION "v1.14")
set(CACTUS_ENGINE_URL "https://codeload.github.com/cactus-compute/jacobi/tar.gz/${CACTUS_ENGINE_COMMIT}")

if(NOT ANDROID)
    message(FATAL_ERROR "cactus_engine requires the Android NDK toolchain")
endif()
if(NOT ANDROID_ABI STREQUAL "arm64-v8a")
    message(FATAL_ERROR "cactus_engine is built only for Android arm64-v8a")
endif()

set(CACTUS_ENGINE_ARCHIVE "" CACHE FILEPATH
    "Optional local Cactus engine v1.14 archive; SHA256 is verified before use")

set(_cactus_archive "")
if(NOT CACTUS_ENGINE_ARCHIVE STREQUAL "")
    set(_cactus_archive "${CACTUS_ENGINE_ARCHIVE}")
elseif(DEFINED ENV{CACTUS_ENGINE_ARCHIVE} AND NOT "$ENV{CACTUS_ENGINE_ARCHIVE}" STREQUAL "")
    set(_cactus_archive "$ENV{CACTUS_ENGINE_ARCHIVE}")
endif()

if(NOT _cactus_archive STREQUAL "")
    get_filename_component(_cactus_archive "${_cactus_archive}" ABSOLUTE)
    if(NOT EXISTS "${_cactus_archive}" OR IS_DIRECTORY "${_cactus_archive}")
        message(FATAL_ERROR "CACTUS_ENGINE_ARCHIVE is not a readable file: ${_cactus_archive}")
    endif()
    file(SHA256 "${_cactus_archive}" _cactus_actual_sha256)
    if(NOT _cactus_actual_sha256 STREQUAL CACTUS_ENGINE_SHA256)
        message(FATAL_ERROR
            "CACTUS_ENGINE_ARCHIVE SHA256 mismatch: expected ${CACTUS_ENGINE_SHA256}, got ${_cactus_actual_sha256}")
    endif()
else()
    set(_cactus_archive_dir "${CMAKE_CURRENT_BINARY_DIR}/source-archive")
    set(_cactus_archive "${_cactus_archive_dir}/jacobi-${CACTUS_ENGINE_VERSION}-${CACTUS_ENGINE_COMMIT}-${CACTUS_ENGINE_SHA256}.tar.gz")
    file(MAKE_DIRECTORY "${_cactus_archive_dir}")
    set(_cactus_need_download TRUE)
    if(EXISTS "${_cactus_archive}")
        file(SHA256 "${_cactus_archive}" _cactus_cached_sha256)
        if(NOT _cactus_cached_sha256 STREQUAL CACTUS_ENGINE_SHA256)
            message(FATAL_ERROR
                "Cached Cactus archive SHA256 mismatch at ${_cactus_archive}: expected ${CACTUS_ENGINE_SHA256}, got ${_cactus_cached_sha256}")
        endif()
        set(_cactus_need_download FALSE)
    endif()
    if(_cactus_need_download)
        set(_cactus_tmp_archive "${_cactus_archive}.download")
        file(REMOVE "${_cactus_tmp_archive}")
        file(DOWNLOAD "${CACTUS_ENGINE_URL}" "${_cactus_tmp_archive}"
            TLS_VERIFY ON
            EXPECTED_HASH "SHA256=${CACTUS_ENGINE_SHA256}"
            TIMEOUT 120
            INACTIVITY_TIMEOUT 30
            STATUS _cactus_download_status)
        list(GET _cactus_download_status 0 _cactus_download_code)
        if(NOT _cactus_download_code EQUAL 0)
            file(REMOVE "${_cactus_tmp_archive}")
            message(FATAL_ERROR
                "Failed to download Cactus engine ${CACTUS_ENGINE_VERSION} (status ${_cactus_download_code})")
        endif()
        file(RENAME "${_cactus_tmp_archive}" "${_cactus_archive}")
    endif()
endif()

set(_cactus_extract_root "${CMAKE_CURRENT_BINARY_DIR}/source")
set(_cactus_src_root "${_cactus_extract_root}/jacobi-${CACTUS_ENGINE_COMMIT}")
set(_cactus_extract_stamp "${_cactus_extract_root}/.archive-sha256")
set(_cactus_stamp_sha256 "")
if(EXISTS "${_cactus_extract_stamp}")
    file(READ "${_cactus_extract_stamp}" _cactus_stamp_sha256)
    if(NOT EXISTS "${_cactus_src_root}/cactus/models/model_qwen3p5.cpp"
        OR NOT EXISTS "${_cactus_src_root}/cactus/engine/engine_model.cpp"
        OR NOT EXISTS "${_cactus_src_root}/LICENSE")
        set(_cactus_stamp_sha256 "")
    endif()
endif()
if(NOT _cactus_stamp_sha256 STREQUAL CACTUS_ENGINE_SHA256)
    file(REMOVE_RECURSE "${_cactus_extract_root}")
    file(MAKE_DIRECTORY "${_cactus_extract_root}")
    file(ARCHIVE_EXTRACT INPUT "${_cactus_archive}" DESTINATION "${_cactus_extract_root}")
    if(NOT EXISTS "${_cactus_src_root}/cactus/ffi/cactus_ffi.h"
        OR NOT EXISTS "${_cactus_src_root}/cactus/models/model_qwen3p5.cpp"
        OR NOT EXISTS "${_cactus_src_root}/LICENSE")
        message(FATAL_ERROR "Unexpected Cactus engine archive layout under ${_cactus_extract_root}")
    endif()
    file(WRITE "${_cactus_extract_stamp}" "${CACTUS_ENGINE_SHA256}")
endif()
if(NOT EXISTS "${_cactus_src_root}/CACTUS_VERSION")
    message(FATAL_ERROR "Cactus engine source is missing CACTUS_VERSION")
endif()
file(READ "${_cactus_src_root}/CACTUS_VERSION" _cactus_version)
string(STRIP "${_cactus_version}" _cactus_version)
if(NOT _cactus_version STREQUAL CACTUS_ENGINE_VERSION)
    message(FATAL_ERROR "Cactus engine version mismatch: expected ${CACTUS_ENGINE_VERSION}, got ${_cactus_version}")
endif()

# Apply only fingerprinted textual changes to exact source files. Every
# replacement must match exactly once; otherwise configuration fails closed.
function(cactus_replace_once content old_text new_text out_var)
    string(LENGTH "${old_text}" _old_len)
    if(_old_len EQUAL 0)
        message(FATAL_ERROR "Empty Cactus patch pattern")
    endif()
    string(REPLACE "${old_text}" "" _removed "${content}")
    string(LENGTH "${content}" _content_len)
    string(LENGTH "${_removed}" _removed_len)
    math(EXPR _matches "(${_content_len} - ${_removed_len}) / ${_old_len}")
    if(NOT _matches EQUAL 1)
        message(FATAL_ERROR
            "Cactus source fingerprint mismatch: expected 1 match, got ${_matches} for pattern:\n${old_text}")
    endif()
    string(REPLACE "${old_text}" "${new_text}" _updated "${content}")
    set(${out_var} "${_updated}" PARENT_SCOPE)
endfunction()

function(cactus_write_if_changed path content)
    set(_old "")
    if(EXISTS "${path}")
        file(READ "${path}" _old)
    endif()
    if(NOT "${_old}" STREQUAL "${content}")
        file(WRITE "${path}" "${content}")
    endif()
endfunction()

set(_cactus_derived_root "${CMAKE_CURRENT_BINARY_DIR}/derived")
file(MAKE_DIRECTORY
    "${_cactus_derived_root}/cactus/ffi"
    "${_cactus_derived_root}/cactus/engine"
    "${_cactus_derived_root}/cactus/graph"
    "${_cactus_derived_root}/cactus/kernel"
    "${_cactus_derived_root}/cactus/models/gemma4")

# 1) engine_model.cpp: honor the caller's 4096/8192 context window and drop
#    the 512 clamp plus its window/sink environment overrides.
file(READ "${_cactus_src_root}/cactus/engine/engine_model.cpp" _engine_model)
cactus_replace_once("${_engine_model}" [==[
    size_t window_size = std::min(context_size, size_t(512));
    size_t sink_size = 4;
    const char* env_window = std::getenv("CACTUS_KV_WINDOW_SIZE");
    const char* env_sink = std::getenv("CACTUS_KV_SINK_SIZE");
    if (env_window) {
        window_size = std::stoul(env_window);
    }
    if (env_sink) {
        sink_size = std::stoul(env_sink);
    }
]==] [==[
    size_t window_size = context_size;
    size_t sink_size = 4;
]==] _engine_model)
cactus_write_if_changed(
    "${_cactus_derived_root}/cactus/engine/engine_model.cpp" "${_engine_model}")

# 2) cactus_init.cpp: hidden v1.14 init takes the requested context size;
#    remove the telemetry-disable env helper (telemetry is a no-op stub).
file(READ "${_cactus_src_root}/cactus/ffi/cactus_init.cpp" _cactus_init)
cactus_replace_once("${_cactus_init}" [==[
static void apply_no_cloud_telemetry_env() {
    if (cactus::ffi::env_flag_enabled("CACTUS_NO_CLOUD_TELE")) {
        cactus::telemetry::setCloudDisabled(true);
    }
}

]==] [==[
]==] _cactus_init)
cactus_replace_once("${_cactus_init}" [==[
    apply_no_cloud_telemetry_env();
]==] [==[
]==] _cactus_init)
cactus_replace_once("${_cactus_init}" [==[
cactus_model_t cactus_init(const char* model_path, const char* corpus_dir, bool cache_index) {
    constexpr size_t DEFAULT_CONTEXT_SIZE = 512;  // matches default sliding window size
]==] [==[
cactus_model_t cactus_engine_init(const char* model_path, size_t context_size, const char* corpus_dir, bool cache_index) {
]==] _cactus_init)
cactus_replace_once("${_cactus_init}" [==[
        if (!handle->model->init(model_path, DEFAULT_CONTEXT_SIZE)) {
]==] [==[
        if (!handle->model->init(model_path, context_size)) {
]==] _cactus_init)
cactus_write_if_changed(
    "${_cactus_derived_root}/cactus/ffi/cactus_init.cpp" "${_cactus_init}")

# 3) cactus_complete.cpp: hidden v1.14 completion entry + compile-time
#    cloud handoff disable.
file(READ "${_cactus_src_root}/cactus/ffi/cactus_complete.cpp" _cactus_complete)
cactus_replace_once("${_cactus_complete}" [==[
int cactus_complete(
    cactus_model_t model,
]==] [==[
int cactus_engine_complete(
    cactus_model_t model,
]==] _cactus_complete)
cactus_replace_once("${_cactus_complete}" [==[
        const bool cloud_eligible = prompt.options.auto_handoff && (!has_images || prompt.options.handoff_with_images);
]==] [==[
        const bool cloud_eligible = false;
]==] _cactus_complete)
cactus_write_if_changed(
    "${_cactus_derived_root}/cactus/ffi/cactus_complete.cpp" "${_cactus_complete}")

# 4) graph_execute.cpp: neutralize capture/profile env probes; defaults are
#    "no capture, no profile", exactly as when the variables are absent.
file(READ "${_cactus_src_root}/cactus/graph/graph_execute.cpp" _graph_execute)
cactus_replace_once("${_graph_execute}" [==[
    auto get_env_int = [](const char* name, int fallback) -> int {
        const char* val = std::getenv(name);
        return val ? std::atoi(val) : fallback;
    };

    auto get_env_str = [](const char* name) -> std::string {
        const char* val = std::getenv(name);
        return val ? std::string(val) : std::string();
    };
]==] [==[
    auto get_env_int = [](const char*, int fallback) -> int {
        return fallback;
    };

    auto get_env_str = [](const char*) -> std::string {
        return std::string();
    };
]==] _graph_execute)
cactus_write_if_changed(
    "${_cactus_derived_root}/cactus/graph/graph_execute.cpp" "${_graph_execute}")

# 5) kernel_deltanet.cpp: drop chunk-size/prefill-old env tuning; unset-env
#    defaults and the runtime CPU path stay unchanged.
file(READ "${_cactus_src_root}/cactus/kernel/kernel_deltanet.cpp" _kernel_deltanet)
cactus_replace_once("${_kernel_deltanet}" [==[
    const char* env_chunk = std::getenv("CACTUS_GATED_DELTANET_CHUNK_SIZE");
]==] [==[
    const char* env_chunk = nullptr;
]==] _kernel_deltanet)
cactus_replace_once("${_kernel_deltanet}" [==[
    const char* force_old = std::getenv("CACTUS_GATED_DELTANET_PREFILL_OLD");
]==] [==[
    const char* force_old = nullptr;
]==] _kernel_deltanet)
cactus_write_if_changed(
    "${_cactus_derived_root}/cactus/kernel/kernel_deltanet.cpp" "${_kernel_deltanet}")

# 6) model_gemma3n.cpp / 7) gemma4/model_gemma4.cpp: split prefill stays on
#    by default; only the disable-by-env clause is removed.
foreach(_gemma_file IN ITEMS
        "${_cactus_src_root}/cactus/models/model_gemma3n.cpp"
        "${_cactus_src_root}/cactus/models/gemma4/model_gemma4.cpp")
    file(READ "${_gemma_file}" _gemma_source)
    cactus_replace_once("${_gemma_source}" [==[
    bool use_split = config_.num_kv_shared_layers > 0
                  && tokens.size() >= SPLIT_PREFILL_MIN_TOKENS
                  && !std::getenv("CACTUS_DISABLE_SPLIT_PREFILL");
]==] [==[
    bool use_split = config_.num_kv_shared_layers > 0
                  && tokens.size() >= SPLIT_PREFILL_MIN_TOKENS;
]==] _gemma_source)
    if(_gemma_file MATCHES "/gemma4/model_gemma4\\.cpp$")
        set(_gemma_out "${_cactus_derived_root}/cactus/models/gemma4/model_gemma4.cpp")
    else()
        set(_gemma_out "${_cactus_derived_root}/cactus/models/model_gemma3n.cpp")
    endif()
    cactus_write_if_changed("${_gemma_out}" "${_gemma_source}")
endforeach()

# Official v1.14 sources, minus files replaced by derived copies and without
# any official telemetry/cloud/audio-FFI implementation.
file(GLOB ENGINE_SRC "${_cactus_src_root}/cactus/engine/*.cpp")
file(GLOB GRAPH_SRC "${_cactus_src_root}/cactus/graph/*.cpp")
file(GLOB KERNEL_SRC "${_cactus_src_root}/cactus/kernel/*.cpp")
set(I8MM_SRC "${_cactus_src_root}/cactus/kernel/kernel_i8mm.cpp")
list(REMOVE_ITEM KERNEL_SRC "${I8MM_SRC}")
file(GLOB MODEL_SRC
    "${_cactus_src_root}/cactus/models/*.cpp"
    "${_cactus_src_root}/cactus/models/gemma4/*.cpp")
list(REMOVE_ITEM ENGINE_SRC "${_cactus_src_root}/cactus/engine/engine_model.cpp")
list(REMOVE_ITEM GRAPH_SRC "${_cactus_src_root}/cactus/graph/graph_execute.cpp")
list(REMOVE_ITEM KERNEL_SRC "${_cactus_src_root}/cactus/kernel/kernel_deltanet.cpp")
list(REMOVE_ITEM MODEL_SRC
    "${_cactus_src_root}/cactus/models/model_gemma3n.cpp"
    "${_cactus_src_root}/cactus/models/gemma4/model_gemma4.cpp")

set(COMMON_INCLUDES
    "${_cactus_src_root}"
    "${_cactus_src_root}/cactus"
    "${_cactus_src_root}/cactus/engine"
    "${_cactus_src_root}/cactus/graph"
    "${_cactus_src_root}/cactus/kernel"
    "${_cactus_src_root}/cactus/ffi"
    "${_cactus_src_root}/cactus/models"
    "${_cactus_src_root}/cactus/models/gemma4"
    "${_cactus_src_root}/cactus/npu"
    "${_cactus_src_root}/cactus/telemetry")

set(COMMON_COMPILE_DEFINITIONS
    PLATFORM_CPU_ONLY=1
    __ARM_NEON=1
    __ARM_FEATURE_FP16_VECTOR_ARITHMETIC=1
    __ARM_FEATURE_DOTPROD=1)

add_library(cactus_i8mm_obj OBJECT "${I8MM_SRC}")
target_include_directories(cactus_i8mm_obj PRIVATE ${COMMON_INCLUDES})
target_compile_definitions(cactus_i8mm_obj PRIVATE
    ${COMMON_COMPILE_DEFINITIONS} CACTUS_COMPILE_I8MM __ARM_FEATURE_MATMUL_INT8=1)
target_compile_options(cactus_i8mm_obj PRIVATE
    -march=armv8.2-a+fp16+simd+dotprod+i8mm -O2 -DNDEBUG -g0 -fPIC
    -fvisibility=hidden -fvisibility-inlines-hidden
    -ffunction-sections -fdata-sections -Wno-missing-field-initializers)
set_target_properties(cactus_i8mm_obj PROPERTIES POSITION_INDEPENDENT_CODE ON)

add_library(cactus SHARED
    ${ENGINE_SRC}
    ${GRAPH_SRC}
    ${KERNEL_SRC}
    ${MODEL_SRC}
    "${_cactus_derived_root}/cactus/engine/engine_model.cpp"
    "${_cactus_derived_root}/cactus/ffi/cactus_init.cpp"
    "${_cactus_derived_root}/cactus/ffi/cactus_complete.cpp"
    "${_cactus_derived_root}/cactus/graph/graph_execute.cpp"
    "${_cactus_derived_root}/cactus/kernel/kernel_deltanet.cpp"
    "${_cactus_derived_root}/cactus/models/model_gemma3n.cpp"
    "${_cactus_derived_root}/cactus/models/gemma4/model_gemma4.cpp"
    "${_cactus_src_root}/cactus/npu/npu.cpp"
    "${_cactus_src_root}/cactus/ffi/cactus_rag.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/cactus_android_adapter.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/upstream_abi_check.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/telemetry_stub.cpp"
    "${CMAKE_CURRENT_SOURCE_DIR}/cloud_stub.cpp"
    $<TARGET_OBJECTS:cactus_i8mm_obj>)

set_target_properties(cactus PROPERTIES
    CXX_STANDARD 20
    CXX_STANDARD_REQUIRED ON
    CXX_EXTENSIONS OFF
    POSITION_INDEPENDENT_CODE ON)

target_include_directories(cactus PRIVATE ${COMMON_INCLUDES})
target_compile_definitions(cactus PRIVATE
    ${COMMON_COMPILE_DEFINITIONS} CACTUS_COMPILE_I8MM)
target_compile_options(cactus PRIVATE
    -march=armv8.2-a+fp16+simd+dotprod -O2 -DNDEBUG -g0 -fPIC
    -fvisibility=hidden -fvisibility-inlines-hidden
    -ffunction-sections -fdata-sections -pthread
    -Wall -Wextra -Wno-missing-field-initializers -Wno-unused-parameter)
target_link_libraries(cactus PRIVATE log android)
target_link_options(cactus PRIVATE
    -Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384
    -Wl,--gc-sections -Wl,--exclude-libs,ALL -Wl,--strip-debug
    -Wl,--version-script=${CMAKE_CURRENT_SOURCE_DIR}/cactus_exports.map)
