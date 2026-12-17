# Mobile voice enrollment

The app has one way to teach 小蜗 the owner's voice: free talk. The reader is
asked to "Tell 小蜗 about your week" and talks for a few sentences while the live
transcript comes in. Their talk becomes a real conversation on Home, and its
audio becomes their voice profile.

## Where it lives

- `app/lib/pages/voice_profile/teach_voice_view.dart` (`TeachVoiceView`) is the
  whole experience: instruction and example topics, a transcript box shown from
  the start with a sound meter, voice-sample progress, Continue (after 15 words)
  and Skip. Hosts supply only the frame and their analytics names.
- First run: `FirstMemoryStep` (`app/lib/pages/onboarding/first_memory/`) puts
  it in the Pocket onboarding card after pairing or choosing to continue without a device.
- Home's "Teach 小蜗 your voice" card and Settings > Voice Profile open
  `VoiceProfilePage` (`app/lib/pages/voice_profile/voice_profile_page.dart`)
  through `openVoiceProfile`. The card shows only with a connected 小蜗 and no
  profile (`HomeProvider.hasSpeakerProfile`).
- Capture: `PipelineActivationCapture`
  (`app/lib/pages/voice_profile/activation_capture.dart`) records through the connected 小蜗 using the app's own capture
  pipeline (live transport; Transcribe Later is suspended while it runs).

## What Continue does

- The recording is closed with `forceProcessingCurrentConversation`, so the
  conversation is summarized now and lands on Home. Continue does not wait for it.
- The dictation's PCM (phone mic, or the 小蜗's opus packets decoded) is uploaded
  to `POST /v3/upload-audio` in the background when it has at least 6 seconds of
  audio and 10 words. Only a 200 sets `hasSpeakerProfile` and fires
  `Speech Profile Upload Succeeded` / `Speech Profile Embedding Stored`;
  failures fire `Speech Profile Upload Failed` and the Home card stays.
- First run records a sample only when no profile exists. The standalone page
  (`standalone: true`) always records one and replaces the profile, then
  restores Transcribe Later if it suspended it and reconnects live capture
  (`onRecordProfileSettingChanged`) once the upload succeeds.
- Skip, back and leaving the screen cancel the recording without a conversation.
- The standalone page never stops, pauses or absorbs a recording the reader
  already has running (it may be a meeting): any phone recording, or a 小蜗
  conversation with words, photos or an open server conversation
  (`liveTranscriptStartedAt`). `recordingInProgress` is checked before capture
  is touched and again after every await in `start()`; the page shows why it
  did not start (no Continue). At Continue, a conversation the server says
  began before the page (its transcript landed late) is neither
  force-processed nor used as the voice sample.
- A 小蜗 recording for Transcribe Later is not busy: the page turns Transcribe
  Later off exactly as the Settings toggle does (same session, transport
  flipped), and the native batch writer finalizes the open file on that edge
  (`BatchAudioWriter.swift`, `OmiBatchAudioWriter.kt`), so it uploads as usual.
- Stopping the page's phone recording always resumes a 小蜗 that connected and
  was parked behind it (`resumeHandedOffPendant: true`; a no-op otherwise). Pausing and
  resuming cannot work: the dictation runs through the same capture session, so
  it would land in that recording's conversation and close it.

## Verification

From `app/`:

```sh
flutter test test/widgets/teach_voice_view_test.dart test/widgets/voice_profile_running_recording_test.dart test/widgets/onboarding_header_spacing_test.dart
```

Visual audit: `onboarding-first-memory`, `onboarding-first-memory-phone`,
`settings-voice-profile`, `settings-voice-profile-device`,
`settings-voice-profile-microphone`, `settings-voice-profile-recording`. Physical-device acceptance still requires
real speech, a conversation on Home, and `GET /v3/speech-profile` turning true
against a dev backend.

Voice enrollment requires a real `HOSTED_SPEAKER_EMBEDDING_API_URL` service and
speech-profile storage. Missing service configuration returns 503 even when
transcription works. Local device QA must check the embedding service and
`GET /v3/speech-profile/status`; a transcript alone is not enrollment.

## Labeling other speakers

Mobile preserves the backend's canonical `speaker_id`; provider labels are not
rewritten. Installed older mobile builds still parse labels. macOS, Windows and
web domain adapters still need a separate canonical-ID adaptation review.

The name sheet edits the selected segments, including previously assigned ones.
Selecting every related segment explicitly sets a speaker-wide default. Labels
are painted only after the REST assignment succeeds; failed saves remain in the
sheet. All assignment routes share the transactional manual command. Name-only
suggestions populate this sheet without creating contacts until accepted.

People shows stored voice readiness, not an enrollment guarantee. A clean labeled
sample with saved audio can teach a later conversation, but live teaching remains
best-effort; labeling before audio arrives or a failed/crashed attempt can be lost.
Reassigning is the current retry. Private-cloud-off suppresses new saved capture
audio; it does not erase earlier samples or universally disable recognition.
On-device/custom STT and multiple people sharing a phone-call channel do not gain
automatic diarization or acoustic recognition from this change.

A changed saved label on summarized completed content offers Reprocess
Conversation beside the transcript. It runs only on a tap; failed regeneration
keeps the label and action. It is not proof that the earlier summary used an
unnamed speaker. No exact historical summary receipt is stored.

## Local fork onboarding (小蜗)

OMI_LOCAL_FORK=true builds skip the account steps. The onboarding is privacy consent, provider cards and the owner voiceprint; with M14 the local fork runs the shared pocket flow, where the voiceprint step is mounted after the 小蜗 is paired (as its own route, so the flow's page indices stay untouched). The voiceprint page reads three sentences **through the 小蜗** — the same microphone the wake word is heard on, because a print taken from another microphone cannot be compared with a wake window — computes a CAM++ embedding from the downloaded local-diar model, stores only the vector under <app support>/voiceprint/owner.json, and deletes the audio. The reader's first conversation is the fallback enrolment: it fills the print only when the reader skipped the voiceprint step, and it never overwrites an enrolled print. The local backend's speech-profile route stores nothing (it answers "ok"), so the local build computes the print itself and does not claim a server-side profile it does not have.

## Wake word and the owner gate (小蜗)

The wake listener is `WakeKwsListener`, owned by `WakeKwsRuntime`; it is not a `WakeWordListener`. It runs only in the local build, only while the Settings → Provider cards → local-kws switch is on, and only when the KWS model is downloaded — otherwise nothing is opened and the capture path is untouched. The listener takes the capture's device audio (the same public tap the live preview uses), decodes it to 16 kHz PCM in its own isolate, and feeds the sherpa zipformer spotter there; the transcript path, the WAL and the socket see the same bytes as before. The default wake phrase is 小蜗助手; the same card edits it.

A recognised phrase does not start anything by itself. The audio around it (1.5 s before, 2.5 s after, 4 s at most) goes to the owner gate, which embeds the window in a worker isolate and compares it with the owner's stored print by cosine similarity. At or above the threshold (0.62) the wake is the owner's and may start the execution; below it the wake is refused. The threshold sits between the local backend's own anchors (0.4 near-match floor, 0.85 confident match), which are calibrated on centroid-vs-centroid comparisons, while the gate compares one short window with an enrolled centroid — see `.agent-brief/m15-report.md`.

Without an enrolled voiceprint the switch is greyed out and points at the enrolment; when a voiceprint is deleted while the switch is on, every wake is refused and the reader is asked to enrol again. A refused wake is silent: no notification, no sound — only a local counter on the voiceprint settings page. The upstream hosted speech-profile service is speaker labelling, not authentication, and the gate never relies on it.

Verification keeps no audio: the window exists in memory for the comparison, the embedding is discarded afterwards, and the logs carry neither audio nor identity text.
