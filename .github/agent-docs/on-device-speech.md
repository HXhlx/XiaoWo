# On-device speech transcription

- `app/ios/Runner/SpeechDeadline.swift` owns deadlines for SpeechAnalyzer availability and recognition. A timeout may leave a shared model download running, but must finish recognition cleanup before replying to Dart. Native speech results and timeout callbacks use the main queue for one-shot completion.
- `PurePollingSocket` keeps one provider operation in flight. Do not wrap it in `Future.timeout`: that cannot cancel native/HTTP work and permits duplicate transcription. Providers own timeouts and throw failures so retained audio can be retried; an empty successful result means no speech.
- Android `SystemAsrPlugin.kt` (`com.omi/system_asr`, the `local-asr-system` card) is one-shot: each `recognize` writes the whole clip to its pipe then closes it, and the timeout scales with the audio — `max(10s, 2×duration)` — rather than a fixed constant. Concurrent calls are safe: each owns its recognizer, pipe and timeout callback, nothing is shared, and cleanup (pipe closed from the writer thread, recognizer destroyed) runs per call before the reply reaches Dart. It also answers `available` (Android 13+ with a recognition service) so callers skip the card without paying a thrown call.
- Speech chain (owner decision 2026-12-09): the phone's system recognizer comes first for whole clips, then the local models (SenseVoice default, whisper fallback), then the cloud cards. The backend's default ASR route is `local-asr-system → local-sensevoice → local-whisper → local-stt → siliconflow → unisound`; each step falls through on a thrown `SttException`. The `/v4/listen` and `transcribe-stream` live windows flush a short clip per recognizer start and skip the one-shot system recognizer (it restarts too slowly); the on-device runner's phone-mic path (`transcribePhoneMicWav`) passes `preferSystem: true`. The reader's own picks still win: an explicitly chosen whisper size beats the system step, a chosen cloud card set as primary beats the local models.
- Native deadline regression: `ruby app/ios/test/speech_deadline_test.rb` (local/CI manifest). Dart regressions (from `app/`): `flutter test test/unit/pure_polling_test.dart test/unit/on_device_transcription_upgrade_test.dart`.

## Phone-mic Bluetooth headset route (owner decision 2026-12-09)

The 此手机 phone-mic lane (`PhoneMicCaptureEngine` + `PhoneBatchMicPump`, Android only) records through a connected Bluetooth headset's microphone by default — the owner wears an **Artone 3** neckloop, which connects as classic A2DP + HFP and exposes a SCO input. `app/lib/backend/preferences.dart` stores the setting `useHeadsetMic` (default true); the 设置 › 录音与转录 toggle (`settings_row_useHeadsetMic`, label `useHeadsetMicRecording`) turns it off, which leaves recording on the phone mic exactly as before.

- **Route choice**: `HeadsetMicPolicy` (pure JVM policy, `app/android/.../phonemic/HeadsetMicPolicy.kt`) decides `HeadsetSco` only when the setting is on, a headset with a SCO input is connected, and the SCO route is up; otherwise `PhoneMic`. `PhoneMicController.attemptBringUp` enters the route before starting the engine and pins the engine to the SCO input.
- **API branch** (in `PhoneMicControllerPorts`, adapted from the owner's `cochlearimplant_flutter` `BluetoothHeadsetLayer`, read-only reference): Android 12+ (SDK ≥ 31) `AudioManager.setCommunicationDevice(TYPE_BLUETOOTH_SCO)` verified by reading `communicationDevice`; older builds `startBluetoothSco()` + `setBluetoothScoOn(true)`. The capture engine records `AudioSource.VOICE_COMMUNICATION` on the SCO route and `MIC` on the phone mic.
- **Fallback**: the route is entered best-effort; if no headset is present, the SCO route refuses, or the headset disconnects mid-capture, the controller rebuilds onto the phone mic — capture never stops and audio is not lost. `HeadsetMicPolicy.shouldFallBackToPhoneMic` is the unit-tested predicate.
- **Release**: `teardownEngine` calls `exitScoRoute` (`clearCommunicationDevice`, `stopBluetoothSco`, `MODE_NORMAL`) so A2DP resumes when recording stops. The phone-mic engine never requests audio focus (unchanged).
- **SCO effects to know**: while the call route is up, A2DP output pauses, the headset link is narrowband/SCO (8 kHz on many devices vs the 16 kHz the engine requests), quality is speech-grade, and the neckloop battery drains faster holding an active HFP/SCO link. Transcription still receives the frames the HAL delivers; a rate mismatch is a B6 check.
- **B5 baseline**: on the K40 with the Artone 3 connected (A2DP + HFP), B5 measured recording on the phone mic at 16 kHz with `mScoAudioState: SCO_STATE_INACTIVE` and A2DP unbroken; playback (再放一遍) went out over A2DP. This phase changes that default — recording now prefers the headset mic.
- **Not yet verified on a device (B6)**: which `dumpsys` shows the SCO route (`dumpsys audio | grep -i sco`, `dumpsys media.audio_policy`), the delivered capture rate over SCO, that read-aloud/再放一遍 is still heard on the neckloop while the call route is up, and that A2DP resumes after the recording switch is turned off.

## Usage count

`On Device Transcription Used` reports route, audio milliseconds and non-empty segment count only. Live allowance/custom sockets aggregate successful delivered chunks and emit once per disconnect; a locally persisted offline WAL emits once. Silence, failures and retries before persistence emit nothing. No transcript text, paths, record ids or device identifiers are admitted. Its executable consumer is `contracts/analytics/consumers/on-device-transcription-usage.json`; trigger regressions are in `app/test/unit/pure_polling_test.dart` and `app/test/unit/on_device_runner_test.dart`.

## Mobile freemium engine rollback

The existing iOS speech channel selects SpeechAnalyzer/SpeechTranscriber on supported iOS 26 hardware and locales, reserving and installing its OS-managed asset through AssetInventory. Unsupported hardware/locales, model-install or recognition failures fall back to the existing on-device SFSpeech path. Existing fallback UX/status strings are retained; there is no Parakeet setup in this path.

`mobile-speech-analyzer-disabled` is an inverted PostHog operational kill switch, registered in `config/feature-flags.yaml`. Missing/false/error/offline keeps the improved engine selected; true forces SFSpeech for both availability probing and transcription. It is read per operation through the existing identity/consent-fenced analytics adapter. Users with analytics disabled retain the shipped new-engine default. The flag does not affect cloud STT, overflow, summaries, schedules or plans.

Android's existing Whisper provider splits canonical PCM WAV input into at most 30-second independent plugin calls. The pinned plugin creates/frees a whisper_context for each call; failure propagates so polling retains the complete input for retry.

## Runtime readiness loss (issue #20484)

Readiness is a point-in-time check. If an SFSpeech request subsequently fails,
`SpeechFallbackCoordinator` probes the real legacy recognizer again. An unavailable
probe becomes `LocalSpeechUnavailable`; a healthy probe preserves the original
failure for ordinary retry. Classification does not parse localized messages or
assume every recognition failure means missing assets. The internal completion is
a typed result, so NSError domain/code survive to the channel and the existing
bounded custom STT log. Timeouts remain failures; successful silence stays empty.

The existing Dart provider maps setup failures to `LocalSttFailure`. Polling keeps
the failed frames, leaves the raw-audio connection running, and retries recognition
only after a successful readiness probe (periodically or via the existing Retry
action). Its memory buffer remains bounded; durable capture/WAL is the authority
for longer outages and restarts. Only the disposable recognition WAV is removed.
No setting, original recording, account data, or firmware is reset, and no paid or
cloud transcription is selected on the user's behalf. The default-off overflow
path already performs a readiness check after its own platform errors.

Verification and rollout checklist:

- [x] Native behavioral regression: readiness lost after a successful probe,
  analyzer fallback and rollback, original diagnostic preservation, healthy
  transient failure, and successful silence.
- [x] Dart provider/polling regression: actionable error, no repeated recognition
  while unavailable, exact retained audio retried after recovery, temporary WAV
  cleanup, and saved recording left intact.
- [ ] Merge and release an iOS build containing this change; no backend deployment
  is required for this app-only fix.
- [ ] Physical iPhone: missing/unavailable assets and permission/Dictation changes
  during capture, recovery in the same session, background/foreground, and saved
  audio after restart. Check both supported SpeechAnalyzer and legacy paths.
- [ ] Physical CV1: compare phone-mic capture with pendant capture, then test each
  affected transcription mode, voice chat, and capture after silence/reconnect.
  Match failures to app/iOS/firmware versions and a private recording timestamp.
- [ ] Clarify the photo source/accessory and reproduce its transfer failure before
  attributing it to the CV1 firmware or claiming an app-side fix.

Firmware AAD/microphone wake behavior remains separate (PR #14156 needs hardware
qualification and release). A phone-side recognizer fix cannot restore audio that
was never sampled or delivered. Keep issue #20484 open pending those checks; its
reported cloud, voice and photo failures are not proven to share this cause.
