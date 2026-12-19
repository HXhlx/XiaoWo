// Android build-only cloud stub: every cloud operation is disabled locally.
// No curl, mbedTLS, endpoint, API key, environment, or thread is referenced.
#include "cactus_cloud.h"

namespace cactus {
namespace ffi {

std::string cloud_base64_encode(const uint8_t*, size_t) {
  return {};
}

std::vector<uint8_t> cloud_build_wav(const uint8_t*, size_t) {
  return {};
}

std::string resolve_cloud_api_key(const char*) {
  return {};
}

CloudResponse cloud_transcribe_request(
    const std::string&,
    const std::string& fallback_text,
    long,
    const char*) {
  CloudResponse response;
  response.transcript = fallback_text;
  response.error = "cloud disabled";
  return response;
}

CloudCompletionResult cloud_complete_request(const CloudCompletionRequest&, long) {
  CloudCompletionResult result;
  result.error = "cloud disabled";
  return result;
}

}  // namespace ffi
}  // namespace cactus
