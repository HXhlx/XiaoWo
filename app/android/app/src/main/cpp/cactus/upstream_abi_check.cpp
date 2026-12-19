// Compile-time ABI checks against the actual official v1.14 header.
// This unit exports nothing; it exists so the adapter's assumptions about
// destroy/reset/completion are checked against the pinned upstream types.
#include <cstddef>
#include <cstdint>
#include <type_traits>

#include "cactus_ffi.h"

static_assert(std::is_same_v<cactus_model_t, void*>, "cactus_model_t is not void*");
static_assert(
    std::is_same_v<cactus_token_callback, void (*)(const char*, uint32_t, void*)>,
    "cactus_token_callback ABI mismatch");
static_assert(
    std::is_same_v<decltype(&cactus_destroy), void (*)(cactus_model_t)>,
    "cactus_destroy ABI mismatch");
static_assert(
    std::is_same_v<decltype(&cactus_reset), void (*)(cactus_model_t)>,
    "cactus_reset ABI mismatch");

using V114CompleteFn = int (*)(
    cactus_model_t,
    const char*,
    char*,
    size_t,
    const char*,
    const char*,
    cactus_token_callback,
    void*,
    const uint8_t*,
    size_t);
static_assert(std::is_same_v<decltype(&cactus_complete), V114CompleteFn>, "cactus_complete ABI mismatch");
