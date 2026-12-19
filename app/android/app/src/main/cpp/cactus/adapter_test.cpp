// Host-side unit test for the Cactus Android FFI adapter.
//
// Compiles adapter.cpp with fake v1.14 engine functions so argument
// validation and the 8-argument to 10-argument completion bridge can be
// checked without the official engine or any model weights.
#include <cassert>
#include <cstddef>
#include <cstdint>
#include <cstdio>
#include <cstring>

extern "C" {
void* cactus_init(const char* model_path, size_t context_size, const char* corpus_dir);
int cactus_complete(
    void* model,
    const char* messages_json,
    char* response_buffer,
    size_t buffer_size,
    const char* options_json,
    const char* tools_json,
    void (*callback)(const char* token, uint32_t token_id, void* user_data),
    void* user_data);
}

namespace {

struct EngineInitCall {
  int count = 0;
  const char* path = nullptr;
  size_t context_size = 0;
  const char* corpus_dir = nullptr;
  bool cache_index = true;
};

EngineInitCall g_init;

struct EngineCompleteCall {
  int count = 0;
  void* model = nullptr;
  const char* messages_json = nullptr;
  char* response_buffer = nullptr;
  size_t buffer_size = 0;
  const char* options_json = nullptr;
  const char* tools_json = nullptr;
  void (*callback)(const char*, uint32_t, void*) = nullptr;
  void* user_data = nullptr;
  const uint8_t* pcm_buffer = reinterpret_cast<const uint8_t*>(0x1);
  size_t pcm_buffer_size = 99;
};

EngineCompleteCall g_complete;

void token_cb(const char*, uint32_t, void*) {}

}  // namespace

extern "C" {

void* cactus_engine_init(
    const char* model_path,
    size_t context_size,
    const char* corpus_dir,
    bool cache_index) {
  ++g_init.count;
  g_init.path = model_path;
  g_init.context_size = context_size;
  g_init.corpus_dir = corpus_dir;
  g_init.cache_index = cache_index;
  return reinterpret_cast<void*>(static_cast<uintptr_t>(0x1234));
}

int cactus_engine_complete(
    void* model,
    const char* messages_json,
    char* response_buffer,
    size_t buffer_size,
    const char* options_json,
    const char* tools_json,
    void (*callback)(const char*, uint32_t, void*),
    void* user_data,
    const uint8_t* pcm_buffer,
    size_t pcm_buffer_size) {
  ++g_complete.count;
  g_complete.model = model;
  g_complete.messages_json = messages_json;
  g_complete.response_buffer = response_buffer;
  g_complete.buffer_size = buffer_size;
  g_complete.options_json = options_json;
  g_complete.tools_json = tools_json;
  g_complete.callback = callback;
  g_complete.user_data = user_data;
  g_complete.pcm_buffer = pcm_buffer;
  g_complete.pcm_buffer_size = pcm_buffer_size;
  return 5;
}

}  // extern "C"

int main() {
  // Invalid inputs must fail closed without touching the engine.
  assert(cactus_init(nullptr, 4096, nullptr) == nullptr);
  assert(cactus_init("", 4096, nullptr) == nullptr);
  assert(cactus_init("/models/qwen3.5-0.8b", 0, nullptr) == nullptr);
  assert(cactus_init("/models/qwen3.5-0.8b", 512, nullptr) == nullptr);
  assert(cactus_init("/models/qwen3.5-0.8b", 4095, nullptr) == nullptr);
  assert(cactus_init("/models/qwen3.5-0.8b", 8193, nullptr) == nullptr);
  assert(cactus_init("/models/qwen3.5-0.8b", 16384, nullptr) == nullptr);
  assert(cactus_init("/models/qwen3.5-0.8b", 4096, "/corpus") == nullptr);
  assert(g_init.count == 0);

  // The two application context sizes are forwarded to the engine.
  void* handle = cactus_init("/models/qwen3.5-0.8b", 4096, nullptr);
  assert(handle == reinterpret_cast<void*>(static_cast<uintptr_t>(0x1234)));
  assert(g_init.count == 1);
  assert(std::strcmp(g_init.path, "/models/qwen3.5-0.8b") == 0);
  assert(g_init.context_size == 4096);
  assert(g_init.corpus_dir == nullptr);
  assert(g_init.cache_index == false);

  assert(cactus_init("/models/qwen3.5-2b", 8192, nullptr) == handle);
  assert(g_init.count == 2);
  assert(g_init.context_size == 8192);

  // The old 8-argument ABI forwards all arguments and explicit null/0 PCM.
  char response[16] = {};
  int result = cactus_complete(
      handle,
      "[{\"role\":\"user\",\"content\":\"hi\"}]",
      response,
      sizeof(response),
      "{\"max_tokens\":8}",
      "[]",
      token_cb,
      reinterpret_cast<void*>(static_cast<uintptr_t>(0x5678)));
  assert(result == 5);
  assert(g_complete.count == 1);
  assert(g_complete.model == handle);
  assert(std::strcmp(g_complete.messages_json, "[{\"role\":\"user\",\"content\":\"hi\"}]") == 0);
  assert(g_complete.response_buffer == response);
  assert(g_complete.buffer_size == sizeof(response));
  assert(std::strcmp(g_complete.options_json, "{\"max_tokens\":8}") == 0);
  assert(std::strcmp(g_complete.tools_json, "[]") == 0);
  assert(g_complete.callback == token_cb);
  assert(g_complete.user_data == reinterpret_cast<void*>(static_cast<uintptr_t>(0x5678)));
  assert(g_complete.pcm_buffer == nullptr);
  assert(g_complete.pcm_buffer_size == 0);

  // Failure return codes and null optional pointers pass through unchanged.
  int failure = cactus_complete(handle, "[]", response, sizeof(response), "{}", nullptr, nullptr, nullptr);
  assert(failure == 5);
  assert(g_complete.count == 2);
  assert(g_complete.tools_json == nullptr);
  assert(g_complete.callback == nullptr);
  assert(g_complete.user_data == nullptr);
  assert(g_complete.pcm_buffer == nullptr);
  assert(g_complete.pcm_buffer_size == 0);

  std::puts("cactus adapter selftest: ok");
  return 0;
}
