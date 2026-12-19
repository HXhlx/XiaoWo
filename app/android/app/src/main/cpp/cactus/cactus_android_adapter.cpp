// Android Cactus v1.14 -> Flutter SDK 1.3.0 FFI adapter.
//
// Bridges the app's old 3-argument cactus_init and 8-argument cactus_complete
// calls to the pinned official v1.14 engine. It includes no engine headers so
// the exported ABI stays independent of C++ headers.
#include <cstddef>
#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define CACTUS_ANDROID_EXPORT __attribute__((visibility("default")))
#else
#define CACTUS_ANDROID_EXPORT
#endif

extern "C" {

typedef void* cactus_model_t;
typedef void (*cactus_token_callback)(const char* token, uint32_t token_id, void* user_data);

// Hidden v1.14 entry points produced by the fingerprinted derived sources.
cactus_model_t cactus_engine_init(
    const char* model_path,
    size_t context_size,
    const char* corpus_dir,
    bool cache_index);

int cactus_engine_complete(
    cactus_model_t model,
    const char* messages_json,
    char* response_buffer,
    size_t buffer_size,
    const char* options_json,
    const char* tools_json,
    cactus_token_callback callback,
    void* user_data,
    const uint8_t* pcm_buffer,
    size_t pcm_buffer_size);

static_assert(sizeof(size_t) == sizeof(void*), "Dart Size maps to a pointer-sized unsigned integer");

CACTUS_ANDROID_EXPORT cactus_model_t cactus_init(
    const char* model_path,
    size_t context_size,
    const char* corpus_dir) {
  if (model_path == nullptr || model_path[0] == '\0') return nullptr;
  if (context_size != 4096u && context_size != 8192u) return nullptr;
  if (corpus_dir != nullptr) return nullptr;
  return cactus_engine_init(model_path, context_size, nullptr, false);
}

CACTUS_ANDROID_EXPORT int cactus_complete(
    cactus_model_t model,
    const char* messages_json,
    char* response_buffer,
    size_t buffer_size,
    const char* options_json,
    const char* tools_json,
    cactus_token_callback callback,
    void* user_data) {
  return cactus_engine_complete(
      model,
      messages_json,
      response_buffer,
      buffer_size,
      options_json,
      tools_json,
      callback,
      user_data,
      nullptr,
      0);
}

}  // extern "C"
