# Provider cards for the local backend

The local fork used to hardcode one upstream per service: `:4000/v1` (LiteLLM)
for chat, `:8200` for speech-to-text, `:8300` for TTS. This replaces those three
constants with provider cards: a card per channel, a model dropdown per service on
each card, and one route per service chosen from the activated cards.

The app is a thin client. It reads the catalog and settings over HTTP and writes
back what the user picks; the backend resolves every call through the same route
chain, so what the settings page shows is what a request actually uses.

## Cards

`tools/flutter_backend/lib/src/provider_catalog.dart` lists the channels:

| id | label | services | key | model download |
|---|---|---|---|---|
| `local-stt` | 本地 STT (FunASR) | speech to text | none | — |
| `local-whisper` | 本地 ASR (Whisper) | speech to text | none | required |
| `local-sensevoice` | 本地 ASR (SenseVoice) | speech to text | none | required |
| `local-asr-system` | 系统语音识别 | speech to text | none | — |
| `local-tts` | 本地 TTS (speaches) | text to speech | none | — |
| `local-tts-sherpa` | 本地 TTS (Melo) | text to speech | none | required |
| `local-llm` | 本地 LLM (llama.cpp) | language model | none | required |
| `local-embed` | 本地嵌入 (bge) | embedding | none | required |
| `local-diar` | 本地说话人分离 | — (see below) | none | required |
| `local-denoise` | 本地降噪 (GTCRN) | — (switch) | none | required |
| `local-kws` | 本地唤醒词 (KWS) | — (switch) | none | required |
| `local-punct` | 本地标点 (CT-Transformer) | — (see below) | none | required |
| `edge` | Edge TTS | text to speech | none | — |
| `minimax` | MiniMax | stt, tts, llm, image | yes | — |
| `qwen` | 千问 Token Plan | stt, tts, realtime, video | yes | — |
| `unisound` | 云知声 | stt, tts | yes | — |
| `mimo` | MiMo | tts, llm, image | yes | — |
| `doubao` | 豆包 Agent Plan | stt, tts | yes | — |
| `siliconflow` | 硅基流动 | asr, tts, llm, embed, vision | yes | — |
| `modelscope` | 魔搭社区 | llm, vision | yes | — |
| `xfyun` | 讯飞 MaaS | llm, embed | yes | — |
| `atomgit` | AtomGit | llm | yes | — |
| `custom` | 自定义 OpenAI 兼容 | llm | yes | — |

Static lists carry the free/0元 tiers first for `siliconflow` (pricing page +
docs free-LLM list), `xfyun` (Spark-X2.6/X2.5 4B/1.7B, OCR VL,
`xop3qwen8bembedding`), and `atomgit` (AtomCode CodingPlan lineup).
ModelScope seeds the inference-enabled catalog snapshot and keeps live
`/v1/models` discovery. Hosted criterion: the model supports the platform's
experience/API with the platform's own key and a plain model id; vendor-suffixed
ids (`:DashScope`) and vendor-key-only models (Kimi, StepFun, inclusionAI Ring)
are excluded from both ModelScope and AtomGit. XingChen is ModelScope-hosted.

Four of the model-download cards serve no routable capability — they exist so
the card page can offer the download and a switch:

- `local-diar`: `/v4/listen` keeps the capture while a conversation runs, and
  `finalize` labels the transcript's speakers (overlap-matched diarization
  spans). `from-segments` (the desktop path) never kept audio and is
  explicitly skipped.
- `local-denoise`: `/v4/listen` runs the stream through a streaming denoiser
  while the card's `audio_denoise` switch is on. Fail-open — a broken model
  passes raw chunks through.
- `local-kws`: powers the local build's wake-word listener. The switch lives in
  app preferences (`kwsEnabled`), and the phrase is stored as
  `wakeWordDisplay` + `wakeWordTokens`; `WakeWordListener` consumes the spotter
  in the foreground and background.
- `local-punct`: `local-sensevoice` post-processes its transcript with it when
  the model is present and the text has no punctuation yet.

## On-device models

`app/lib/local_backend/on_device_models.dart` owns the download list; the
bytes land in `<app support>/models/`. Mirrors are tried domestic-first
(hf-mirror.com, then huggingface.co); models with no HF copy at all come from
the k2-fsa GitHub release. Sizes are the published blob sizes.

| card | model | download | source |
|---|---|---|---|
| `local-whisper` | ggml-tiny.bin | 78 MB | HF `ggerganov/whisper.cpp` |
| `local-sensevoice` | sherpa-onnx sense-voice zh-en-ja-ko-yue int8 | 240 MB | HF `csukuangfj/sherpa-onnx-sense-voice-…` |
| `local-embed` | bge-base-zh int8 + vocab | 103 MB | HF `Xenova/bge-base-zh-v1.5` |
| `local-llm` | Qwen3-0.6B Q4_K_M GGUF | 397 MB | HF `unsloth/Qwen3-0.6B-GGUF` |
| `local-tts-sherpa` | vits-melo-tts-zh_en int8 + lexicon + tokens + 3 rule fsts | 61 MB | HF `csukuangfj/vits-melo-tts-zh_en` |
| `local-diar` | pyannote segmentation + 3D-Speaker CAM++ zh/en | 34 MB | HF `csukuangfj` |
| `local-denoise` | GTCRN gtcrn_simple.onnx | 0.5 MB | k2-fsa release (sha256 pinned in source, verified) |
| `local-kws` | zipformer wenetspeech 3.3M int8 (tar.bz2 → 4 files, ≈5 MB on disk) | 33 MB | k2-fsa release |
| `local-punct` | ct-transformer zh-en int8 | 76 MB | HF mirror, byte-identical to the official k2-fsa tarball (sha256 verified) |

The `local-kws` archive is the one `.tar.bz2` artifact: the downloader extracts
the int8 encoder/decoder/joiner and `tokens.txt` out of it — a missing member
fails the download rather than leaving a half model that looks present.

GTCRN and the KWS zipformer have no Hugging Face copy (the `csukuangfj`
repositories 401), so those two downloads depend on GitHub being reachable.

## Switches

| switch | where | effect |
|---|---|---|
| `audio_denoise` | `GET`/`PUT /v1/provider/flags` | `/v4/listen` denoises while on (default off) |
| `kwsEnabled` | app `SharedPreferencesUtil` | user intent only; no consumer yet |

Both switches show on the card page only after the card's model is
downloaded.

Each channel carries `staticModels` — one list per service, newest first. A card
opens with every service it supports, each row a dropdown; the selected value is
the card's `selectedModels[service]`, and an empty selection means the first entry
of the sorted candidate list (newest stable release; previews are dropped when a
stable exists). Discovery over `/models` merges into that list and is never
required for the default to work.

A channel counts as **activated** when it needs no key (the local trio and Edge) or
has one stored. Keys live in the SQLite settings table under `provider_key:<id>`,
never in the settings JSON and never in an HTTP response.

## Routes

One route per service, each a primary card plus ordered fallbacks
(`provider_settings.dart` → `RouteChain`). The unified-channel section on the
settings page edits them and only lists activated cards for that service.

A fresh install routes speech to text → `local-asr-system` (the phone's own
speech recognizer; nothing to download, falls through on a host without one),
then the local models `local-sensevoice` → `local-whisper` → `local-stt`, then
the cloud cards `siliconflow` and `unisound`. Text to speech → `local-tts`, and
language model → the first activated cloud card in the fallback chain. The
on-device `local-llm` card stays available but opt-in for offline or private
use.

The `/v4/listen` live window and `/v2/voice-message/transcribe-stream` flush a
short clip per recognizer start, which the one-shot system recognizer cannot
serve (it would restart every few seconds); those routes skip `local-asr-system`
and start at the local models. Whole-clip routes (`/v2/voice-message/transcribe`,
`/v2/sync-local-files`, the on-device runner) keep the system-first chain.

Resolution (`provider_router.dart` → `ProviderRouter.resolve`) walks the chain,
skips a card that no longer supports the service or lost its key, and hands the
first usable one to the client. Unsupported protocols fall through to the next
card rather than sending a wrong body: only OpenAI-compatible chat, multipart
transcription and `/v1/audio/speech` are implemented today.

## Endpoints

| Method | Path | Purpose |
|---|---|---|
| GET | `/v1/provider/catalog` | every channel with capabilities and static models |
| GET | `/v1/provider/settings` | cards + routes |
| PUT | `/v1/provider/settings` | save cards + routes |
| GET | `/v1/provider/active` | service → activated card ids (the unified picker) |
| PUT | `/v1/provider/key` | store a key; answers only `{activated: bool}` |
| POST | `/v1/provider/discover` | candidate models for one card + service |
| PUT | `/v1/provider/model` | report an on-device model downloaded (activates the card) |
| DELETE | `/v1/provider/model` | drop the model row (card deactivates) |
| GET | `/v1/provider/flags` | card switches (`audio_denoise`) |
| PUT | `/v1/provider/flags` | flip a switch, returns the resulting flags |

`/v1/auto/model-pick` and `/v1/tts/voices` now report the routed channel instead of
the old constants.

## App

`app/lib/pages/settings/provider_cards_page.dart`, reachable from Settings →
Recording & Transcription → Provider cards. The page shows one "Local models"
card that groups every `local-*` engine (pick one engine per service; the pick
becomes that service's primary route on save) plus the on-device utilities
(diarization, denoise, wake word, punctuation), and one card per cloud supplier
listing every service it offers. Expand a card to change each service's model or
paste its key; the unified-channel dropdowns below the cards pick the provider
per service.

## Tests

`tools/flutter_backend/test/provider_test.dart` covers catalog invariants, the
newest-first ordering, settings round-trip, resolution skipping unactivated cards,
and the HTTP surface. `tools/flutter_backend/test/diarization_test.dart` covers
the label matcher, the audio scratch table, the switches, and the
`/v4/listen` → `finalize` chain with injected fakes.
`app/test/unit/provider_settings_api_test.dart` pins the wire
contract the page depends on. `app/test/pages/settings/provider_cards_page_test.dart`
pins the card layout: one local card with every local engine inside its service
dropdowns, all cloud supplier cards shown, and the selected local engine saved as
that service's primary route.

```bash
cd tools/flutter_backend && dart test
cd app && flutter test test/unit/provider_settings_api_test.dart test/unit/local_backend_pure_functions_test.dart
```

## Known gaps (deliberate)

- The phone app never calls `{id}/finalize` for a live capture (its
  process-in-progress POST returns the benign 404, and the WAL runner creates
  the conversation through `from-segments`, which skips diarization by
  design). Diarized labels therefore materialize through an explicit
  `finalize`/`reprocess` call — the desktop client or a direct request. A
  phone-side trigger would need the runner to finalize after `from-segments`.
- KWS has no resident consumer: the switch records intent only.
- The melo TTS surface runs one engine load per synthesis (worker isolate);
  a resident engine would cut ~1s off each reply.
