# Mobile on-device overflow

The `mobile-on-device-overflow` rollout was retired at its default-off behavior.
The retained on-device overflow surfaces stay disabled; there is no runtime or debug flag override.

The existing WAL / native batch writer owns audio. `on_device_only` excludes a WAL
from all cloud-audio drains; `omibatchoverflow` identifies native batch files in
the existing recordings directory. The account-owned WAL index commits results
before the conversation provider publishes them. Every asynchronous operation
is fenced by the WAL session generation; retries use a stable from-segments
`client_session_id`. Input is decoded in independent 30-second windows, with
word times from native engines and one unlabeled voice.

Apple SpeechTranscriber is preferred on supported iOS 26 devices/locales. Its
assets use AssetInventory reservations and OS installation progress. English
Parakeet TDT v2 uses FluidAudio revision
`19600a485baa4998812e4654b70d2bab8f2c9949` on iOS 17+. The app remains iOS 15:
a separate iOS-17 framework is embedded and dynamically loaded after an
availability check. Older/unsupported locales retain lower-quality SFSpeech.
Android runs sherpa-onnx (arm64 only) with one model chosen by transcription
language (`asr_model_catalog.dart`): Parakeet TDT 0.6B v3 int8 for its 25
European languages (640 MiB), SenseVoice-small int8 for zh/yue/ja/ko (226 MiB),
otherwise Whisper small int8 (358 MiB). Phones reporting under 4.5 GiB of memory
(below the 6 GB class) get Whisper base int8 (153 MiB) instead of Parakeet or
Whisper small. The reader can pick a model instead of Auto. Only the chosen
model is downloaded (`sherpa_on_device_model.dart`): Wi-Fi and charging by
default (leaving Wi-Fi or unplugging pauses it, keeping partial files), per-file
HTTP range resume, SHA-256 check, retry; changing the choice deletes the other
model. When the language moves to a model that is not installed, its audio stays
pending and the status offers that download. The live on-device STT setting (Settings ›
Transcription) on Android now leads with SenseVoice (owner decision 2026-12-09): each ~5 s
polling window is transcribed whole by the process's shared `SenseVoiceDecoder`,
falling back to whisper.cpp (`OnDeviceWhisperProvider`) only for an explicitly
picked whisper size, a low-memory phone (<3.5 GB), or when a whisper model is on
disk but SenseVoice is not. iOS keeps Apple's recognizer. The embedded local backend's provider
router (the 小蜗 phone build's default ASR path, which transcribes the phone-mic
batch uploads) leads its chain with `local-sensevoice` (owner decision
2026-12-08) and falls back to whisper (`local-whisper`/`local-stt`) when the
SenseVoice model is not on disk. iOS Parakeet v2 is approximately 443 MiB;
there is no 小蜗 package download for Apple speech.
Wi-Fi-only setup checks connectivity and cancels native setup if Wi-Fi leaves.
Apple ultimately manages its asset lifetime; there is no remove-model button
for OS-managed engines.

The chain (owner decision 2026-12-09) is: the phone's own speech recognizer
(`local-asr-system`, no download; Android 13+ with a recognition service and the
mic permission) first for a whole clip, then the local models (SenseVoice
default, whisper fallback), then a filled-key cloud card. The embedded provider
router's default ASR route reflects it, and the `/v4/listen` live window skips
the one-shot system recognizer because it would restart every ~6 s.

The phone mic in 此手机 (Android): the `PhoneBatchMicPump` journals opus frames
into the Standard batch lane. Choosing 此手机 stamps those sealed WALs
`onDeviceOnly` at creation (`MobileStandardBatch.route(phoneOnly:)` →
`MobileBatchBuffer.append`), so no cloud drain touches them. The on-device runner
transcribes them through `phoneMicTranscriber`, which reuses the same live
recognizer as the live route (`OnDeviceLiveProvider`/`chooseLiveEngine`: SenseVoice
by default, whisper fallback) — never the sherpa model, so no second SenseVoice
copy downloads and no charger is required. When the whole queue is phone-mic the
runner runs on seal without waiting for the schedule; it posts the text to the
embedded backend (from-segments) and never uploads audio.

While the shared SenseVoice model downloads (`SenseVoiceDownload.inProgress`, set
around every download entry point), `SyncProvider` holds automatic uploads: the
backend ASR chain would otherwise fall past the missing model to whisper and mint
hallucinated conversations (B3 D-B3-1). Waiting WALs drain once it lands; a manual
Sync still uploads. Switching the transcription mode wakes both the upload
coordinator and the on-device runner, so a backlog starts within a minute with no
foreground flip (D-B4-4). A transcript that is only punctuation or whitespace is
no content: the backend skips it (`hasNoWords`) and the runner throws
`OnDeviceNoSpeech` (D-B4-2).

The default policy runs while charging. The existing UIDevice / BatteryManager
channel supplies power. Foreground checks run every 30 seconds, and Transcribe
Now runs the same pipeline. iOS BGProcessingTask requests external power for
charging runs and reschedules after completion/expiry; iOS decides when they
execute. Background execution and cold-launch behavior need phone acceptance.
Android uses WorkManager charging constraints and a retained headless Dart
entry point. A live UI engine is reused; UI startup fences a headless writer
before loading the shared WAL index. Workers have an eight-minute time budget
and retain audio for retry if stopped. Both OS schedulers are best effort. “As you talk” works from finalized
WAL/native batch files, so its latency includes the existing file rotation
boundary (native pendant batches currently rotate at 15 minutes).

Foundation Models availability is checked at runtime. Fresh sessions summarize
bounded UTF-8 chunks, then reduce notes to the projection limits. A local summary
uses the existing hash-bound `client_processing` contract with `runtime=local`.
Transcript text and the display projection are submitted to the normal
from-segments path; original audio stays on the phone. Unsupported devices use
cloud processing of transcript text. No live-STT hours are consumed by this
ingestion path. “Keep everything on this phone” creates transcript-only local
conversations and sends neither audio nor transcript nor summary.

`/reprocess` regenerates intelligence from the saved transcript; it does not
rerun STT. The cloud re-transcription action stays hidden for these recordings.
Phone energy, thermal behavior, unattended scheduling, phone throughput, and
long-session conversation boundaries remain unmeasured. Mac benchmark numbers
are disagreement with cloud, not truth-labelled accuracy.
