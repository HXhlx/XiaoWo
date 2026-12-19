# Android Cactus v1.14 engine (arm64-v8a)

This directory builds **one** `libcactus.so` from the official Cactus engine
`v1.14` (commit `40a7123b0788f5b38c5fe0daa0d909b4286fe773`) so the app's pinned
Flutter `cactus 1.3.0` text-FFI path can load Qwen3.5 int4 weights. The upstream
repository is now `cactus-compute/jacobi`; `v1.14` still points at the same
commit.

## Source pin and archive

The archive SHA256 is fixed in `CMakeLists.txt` and verified in both modes:

- Canonical URL:
  `https://codeload.github.com/cactus-compute/jacobi/tar.gz/40a7123b0788f5b38c5fe0daa0d909b4286fe773`
  (expected SHA256 `c69b856accf905381d725500e031f0618355dfc4a542d23a931fc16f6d712ffd`,
  14,763,477 bytes, top-level `jacobi-40a7123b0788f5b38c5fe0daa0d909b4286fe773/`).
- `-DCACTUS_ENGINE_ARCHIVE=/path/to/jacobi-v1.14.tar.gz` (or the
  `CACTUS_ENGINE_ARCHIVE` environment variable) uses a local copy only after
  its SHA256 matches. No other environment is read and no private path is
  built in.
- Without it, the arm64 Android configure downloads the exact codeload URL
  with `TLS_VERIFY ON` and `EXPECTED_HASH`. A valid archive already in
  `CMAKE_CURRENT_BINARY_DIR/source-archive/` is reused, never re-downloaded;
  the cache filename includes the commit and SHA256 so an older archive cannot
  be mistaken for this one. A missing or mismatched archive fails
  configuration; it never falls back to another engine version.

GitHub-generated archives can change their top-level name or compression when
a repository is renamed or its archive settings change. This build treats that
as a hard hash/layout mismatch and refuses to continue; for offline or
reproducible builds, pass an already verified archive explicitly.

The archive is extracted into the CMake binary directory. Nothing from it is
committed to git.

## Minimal derived changes (fingerprinted)

Only seven exact source files are copied and changed; each replacement must
match exactly once at configure time or configuration fails:

1. `cactus/engine/engine_model.cpp` — use the caller's 4096/8192 window and
   remove the 512 clamp and `CACTUS_KV_WINDOW_SIZE/SINK_SIZE` overrides.
2. `cactus/ffi/cactus_init.cpp` — hidden `cactus_engine_init(..., size_t
   context_size, ...)` passes the requested window to `Model::init`; the
   telemetry-disable environment helper is removed.
3. `cactus/ffi/cactus_complete.cpp` — hidden `cactus_engine_complete` and a
   compile-time `cloud_eligible = false`.
4. `cactus/graph/graph_execute.cpp` — capture/profile environment probes
   return their unset-variable defaults (no capture, no profile).
5. `cactus/kernel/kernel_deltanet.cpp` — chunk-size/prefill-old environment
   probes become `nullptr`, keeping the unset-variable defaults.
6. `cactus/models/model_gemma3n.cpp` and
   `cactus/models/gemma4/model_gemma4.cpp` — remove only the
   split-prefill-disable environment clause; split prefill stays on by default.

Runtime CPU (`getauxval`) detection and computation paths are unchanged. No
global `getenv` interposition or process-environment writes are added.

Official telemetry and cloud implementations are not compiled or linked;
`telemetry_stub.cpp` and `cloud_stub.cpp` provide local no-op/disabled
definitions. No libcurl, mbedTLS, cloud key, endpoint, or environment-based
network disable is present.

## Exported ABI

`cactus_exports.map` exports exactly the four entry points used by the app's
lazy `package:cactus` FFI path:

- `cactus_init(const char*, size_t, const char*)` — old 3-argument ABI,
  accepts only 4096/8192, non-empty path, and `corpus_dir == nullptr`.
- `cactus_complete(model, messages, buffer, size, options, tools, cb, user)` —
  old 8-argument ABI, forwards explicit `nullptr/0` PCM to the 10-argument
  v1.14 implementation.
- `cactus_destroy`, `cactus_reset` — official v1.14 implementations with the
  unchanged old ABI.

The app imports only `cactus/src/services/context.dart`; Dart top-level finals
are lazy, so `cactus_embed`, `cactus_transcribe`, and `libcactus_util.so` are
never looked up. If those unused SDK methods are called later, they fail at
lookup instead of silently using the old engine.

## Build and test

Build only through the Android NDK toolchain (arm64-v8a, API 29, 16 KB page
alignment, `c++_static`). `omittsmp3` and every other ABI still build from
`../CMakeLists.txt` unchanged.

The host-side adapter test compiles `cactus_android_adapter.cpp` with fake
engine functions. Run these commands from the repository root, using a private
temporary directory for the test binary:

```sh
tmp="$(mktemp -d "${TMPDIR:-/tmp}/cactus-adapter-test.XXXXXX")"
g++ -std=c++20 -Wall -Wextra \
  app/android/app/src/main/cpp/cactus/cactus_android_adapter.cpp \
  app/android/app/src/main/cpp/cactus/adapter_test.cpp -o "$tmp/adapter_test"
"$tmp/adapter_test"
rm -rf "$tmp"
```

The artifact check script takes the parent directory of the four CMake build
dirs (`build-arm64-v8a`, `build-armeabi-v7a`, `build-x86`, `build-x86_64`) from
the repository root:

```sh
python3 app/scripts/check_cactus_android_engine.py --build-root /path/to/build-root
```

## License

The upstream license and third-party notices are packaged under
`app/android/app/src/main/assets/third_party/cactus/`. Cactus v1.14 is
source-available, not OSI open source: it allows personal, educational,
research, non-commercial use, and organizations below the license thresholds;
other use needs a commercial license from Cactus Compute, Inc. See the
packaged `LICENSE` for the exact terms.
