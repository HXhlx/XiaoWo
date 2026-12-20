# flutter_backend

In-process local backend for the 小蜗 app: a Dart reimplementation of the
upstream omi Python backend's HTTP/WebSocket wire contract. The package is
**embedded inside the Flutter app** — `app/` depends on it via a pubspec path
dependency, and there is no standalone server anymore.

With `--dart-define=OMI_EMBEDDED_BACKEND=true`, the app's
`app/lib/local_backend/embedded_backend.dart` calls `LocalBackendServer.start()`
inside the app's own process (loopback, OS-chosen port) and overrides
`Env.apiBaseUrl`, so the on-phone build needs no second process, no
`adb reverse`, and no PC on the wire.

SQLite storage lives at a host-supplied path (`<application support>/omi_local.db`
in the app). No Firebase, GCS, Typesense, Stripe, Redis or Cloud Tasks. Identity
is a single local user (`local-dev-user`): any `Authorization: Bearer …` maps
to it.

## Inference surfaces

Embedded deployments run inference in-process through on-device surfaces —
whisper.cpp (`local-stt`/`local-whisper`), sherpa-onnx SenseVoice
(`local-sensevoice`), system speech TTS (`local-tts`) and sherpa-onnx Melo
(`local-tts-sherpa`), four Qwen3.5 0.8B/2B models through Edge AI's llama.cpp
backend (the default) or Cactus on Android arm64 (`local-llm`), bge embeddings via
onnxruntime_v2 (`local-embed`), plus the two `/v4/listen` processors:
sherpa-onnx speaker diarization (`local-diar`) and streaming GTCRN denoise
(`local-denoise`). All are injected through `LocalBackendServer.start`.
When a surface is absent the corresponding route degrades to a documented
status (STT/TTS 503; embeddings stubbed at 1024 dims) instead of crashing.

Provider cards let the app pick a different channel and model per service, and
every call resolves through that route. See [PROVIDER_CARDS.md](PROVIDER_CARDS.md)
for the card list, the on-device model download sources, and the card switches.

## Surface

- **conversations**: list/get/create-from-segments/delete/finalize/reprocess/
  title/visibility/starred/count/live/search/segments — with an in-process
  pipeline on `finalize` (LLM notes + memory extraction + action-item
  derivation, replacing the Cloud Tasks sweeper). Every enabled
  `conversation_processing` app runs in that pipeline and its output lands in
  the conversation's `apps_results` / `suggested_summarization_apps`;
  `reprocess?app_id=` re-runs one app.
- **agent tools**: `/v1/tools/*` (memories, conversations, search-chunks,
  action-items CRUD, calendar-events) answers the desktop `ToolResponse`
  envelope `{tool_name, result_text, is_error, sources}`; `/v1/agent/tools`
  and `/v1/agent/execute-tool` describe and run the same tool set.
- **chat tools**: `/v2/messages` honours a `device_tools` list — the loop
  emits `tool: <base64 {call_id,tool,arguments}>` SSE frames for tools only the
  device can run, waits for `POST /v2/messages/device-tool/{call_id}/result`
  (180 s timeout), and feeds the result back. `/v2/chat/completions` passes
  OpenAI `tools`/`tool_choice` through the same prompt-level protocol and
  answers `tool_calls` + `finish_reason: "tool_calls"`. The on-device models
  have no native tool calling, so both paths use a JSON output protocol.
- **mcp**: `POST v1/mcp` is an MCP **server** (Streamable HTTP, JSON-RPC 2.0):
  `initialize`, `tools/list`, `tools/call` over the same tool set. `POST
  v1/apps/mcp` is an MCP **client**: it connects to an external MCP server,
  lists its tools, and registers them as an app (`chat_tools` +
  `external_integration.mcp_server_url`). Each registered tool joins the chat
  tool loop above and runs **server-side** — no `tool:` frame, because the
  client cannot execute it.
- **memory**: `v3/memories` CRUD/batch, `memory/search`, `memory/vector/search`,
  `v1/memories/extract`, review queue, ledger. Vector search prefers a
  host-injected `MemoryVectorIndex` (ObjectBox HNSW on device), falls back to
  the sqlite-vector mirror, then to the exact Dart cosine scan.
- **chat**: `v2/chat/completions` (desktop, non-stream + SSE),
  `v2/messages` (小蜗 SSE grammar `data:`/`message:`/`done:`),
  `v2/chat-sessions`, `v2/desktop/messages`, `v2/initial-message`, files.
- **memory**: `v3/memories` CRUD/batch, `memory/search`, `memory/vector/search`,
  `v1/memories/extract`, review queue, ledger.
- **tasks**: `v1/action-items` CRUD + completed toggle + batch/share/search;
  `v1/goals` (+ `/all`, canonical, progress, advice); `v1/folders`.
- **users**: profile, ai-profile, people, daily summaries (built from that day's
  conversations), preferences, export, flags (empty).
- **speech**: `v1/stt/transcribe`, `v2/voice-message/transcribe`,
  `v1/tts/voices`, `v1/users/voice`, `v2|v1/tts/synthesize`.
- **live**: WebSocket `v4/listen` + `v4/web/listen` (PCM batching → local STT,
  小蜗协议同款 segment-array and finalization frames),
  `v2/voice-message/transcribe-stream`. While the `local-denoise` card is
  active and its switch (`audio_denoise`) is on, the stream runs through a
  streaming denoiser (fail-open: a broken model passes raw chunks through).
  While `local-diar` is active, the whole capture is kept in the
  `conversation_audio` table (10s rows, capped at 30 minutes of live audio),
  and `finalize` labels the transcript's speakers from it before the pipeline
  runs. The rows stay for 30 days, matching local audio retention; only a
  conversation delete or the age sweep removes them. The kept capture is also
  the conversation's playback artifact: `GET v1/conversations/{id}` carries
  its `audio_files` entry and `conversation_audio` spans stamp, and
  `v1/sync/audio/{id}/urls` (+ `/artifact`) serve the WAV the app's
  transcript-seek player consumes.
- **desktop glue**: `v2/realtime/session` (inert mint), `v1/proxy/gemini/*`
  (generateContent via LLM, embeddings stubbed), `v2/desktop/prompts`,
  `v1/users/me/{subscription,usage-quota,trial}`, `v1/auto/model-pick`.
- **sync**: `v2/sync-capture-manifest`, `v2/sync-capture-end`,
  `v2/sync-local-files` (ledgered in `sync_ledger`).
- **long tail**: announcements, firmware, episodes, review, entities, screen
  activity, integrations, calendar, imports, workstreams, wrapped, csat, jit,
  dev API, MCP, billing (local no-op), phone, task integrations — each returns a
  well-formed payload, never a bare 404 for a route a released client calls.

Unknown paths still return FastAPI-shaped `{"detail": "Not Found"}` 404s.

## Layout

```
lib/embedded.dart          LocalBackendServer — the embedded entry the app hosts
lib/src/db.dart            SQLite schema + LocalDb
lib/src/router.dart        Api: primary routes, WS, dispatch, SSE
lib/src/extra_routes.dart  ExtraRoutes: long-tail surface + fallbacks
lib/src/{conversation,store}.dart      Conversation model + persistence
lib/src/{knowledge,user_store,chat,pipeline}.dart  domain stores + v3 pipeline
lib/src/provider_*.dart    provider cards, routing, surfaces, catalog
test/                      route + store tests (dart test)
docs/PORT-PLAN.md          the original port plan (historical)
```

## Verify

```bash
dart analyze        # clean
dart test           # run the test suite
```

## Not ported

Payments/Stripe, referrals, subscription enforcement, cloud admin/scheduler
sweeps, Google Calendar/X OAuth, Neo4j knowledge-graph rebuild, Twilio calls,
marketplace network — each has a local no-op or empty payload instead.

MCP **client** (`POST v1/apps/mcp`) is implemented; an OAuth-gated external
server returns a clear error instead of authorizing (no browser OAuth on the
embedded loopback backend). `connectors/synthesize` remains a no-op.
