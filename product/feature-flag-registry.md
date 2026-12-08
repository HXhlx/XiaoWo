<!-- feature-flag-registry as-of: 2026-11-30 -->

# Feature-flag authority registry

GENERATED from `config/feature-flags.yaml` by `scripts/render_feature_flag_registry.py`; do not edit.

Boolean `fail` fields for migrated switches are generated from the shared parser's
missing-value policy. `CAPTURE_COVERAGE_MODE` off/shadow preserves the legacy token
grammar; serve uses `refactor_modes.default_on/default_off`. Explicit child settings
override repeat-work inheritance only in serve mode. Check with `--check-parsers`.

Flipping a row here does not turn a feature on; PostHog / bundle identity /
`runtime_env` remain the live levers. This file is a catalog of *which* lever
owns each gate, not the switch itself.

`terminal` records the reviewed end state: `on` graduates a feature, `off`
kills it, `keep` retains an ops kill or config switch, and `undecided` means
no terminal ruling is recorded yet.

## Contributing registry rows

- Deadline and decided-reader failures gate new or edited rows and keys with added readers, including aliases, against the merge-base with `origin/main`. The registry's consistency checks still scan the entire tree.
- [The committed debt baseline](../../config/feature-flag-registry-baseline.json) records the initial overdue keys and their required actions. It may only shrink as rows are resolved. The daily deadline tracker lists overdue rows even when the diff leaves them untouched.
- A reviewed [ruling record](../../config/feature-flag-registry-rulings.json) lists approved `keys`, a `decision_ref`, and a `done_by` date. For those keys, it defers earlier review and ramp deadlines through the completion date and seven-day grace. Keep the original dates and extension. After the grace period, the original deadlines apply again.
- One due date: the later of `review_by` and `extension.until`; pending rollout ramps also enforce `done_by` with the same extension and seven-day grace.
- One `extension: {until, reason, by, granted}` per row, at most 14 days; grants cannot be future-dated. Explain the delay and name the owning lane. Do not move original dates later or remove an applicable ramp deadline.
- The owner cap of five counts pending/undecided rollout rows without a live dated ramp, including ramps past grace and all additions in the same diff; shared rows count once per distinct lane token, and new rows cannot name account tokens.
- `ops_kill` defaults on: off is the kill; opt-in behavior is a `rollout` or `config_switch`.
- Default to merging live with no flag for pure code changes with a clean revert.
- Use a flag only for a cohort ramp, an incident kill, cost, or custody risk.

Edit `config/feature-flags.yaml`, then regenerate this document with
`python3 scripts/render_feature_flag_registry.py`. A `ramp` object is optional
for existing rows. It is required for `lifecycle: rollout` rows that are
pending (`decision: pending` or `terminal: undecided`) and created on or after
2026-10-21. Include every field below; `done_by` must be on or before
`review_by`.

- `cohorts`: ordered rollout steps, ending in the full intended cohort;
  a single-user step such as `David-only` cannot be terminal.
- `clean_metric`: the metric that must stay clean before expansion.
- `expander`: the session, role, or person responsible for each expansion.
- `done_by`: the date the ramp reaches its final cohort.

Example:

```yaml
ramp:
  cohorts: ["release-probe", "1%", "5% 3h", "25%", "100%"]
  clean_metric: "checkout_error_rate"
  expander: "release-owner session"
  done_by: "2026-11-15"
```

Rows created before the cutoff stay grandfathered when `ramp` is absent;
the checker warns and reports their count. Ramp or retire this debt.

This is **not** a second classification of deployment wiring. Secret vs config
vs `public_build` still lives only in
[`config/deployment-setting-classification.json`](../../config/deployment-setting-classification.json)
and [`deployment-setting-classification.mdx`](deployment-setting-classification.mdx).
## How to read the three authorities

### Bundle identity

Omi Beta (`com.omi.computer-macos.beta`) vs stable (`com.omi.computer-macos`).
Use this for dogfood features whose backend half is only on the **dev** API:
Beta is the only production-family identity that talks to that API
(`DesktopBackendEnvironment.shouldForceDevelopmentServingEndpoints`). Stable
stays dark until an explicit PostHog enable flag is true. Named/dev bundles
are a third identity (non-production) and usually take a local `OMI_FORCE_*`
override instead of PostHog.

### PostHog (project 302298)

Per-user, percent, or remote kill **without a new build**. The SDK
(`PostHogManager.isFeatureEnabled`) is fail-closed while uninitialized: a
missing row is `false`. That is why a Beta-by-default feature needs an
**inverted kill** (`*_kill` true means off) so "flag missing" leaves Beta on,
and why a dark production launch needs a **positive** enable flag so "flag
missing" stays off.

### `runtime_env`

Whole environment or Cloud Run job, declared in
`backend/deploy/runtime_env/{_base,dev.overlay,prod.overlay}.yaml`. Use this
for fleet-wide backend switches. Do not put those in PostHog.

The source of truth is the composed manifest (`backend/deploy/runtime_env.yaml`)
plus the GKE listener/pusher values. A flag value in this registry describes
repository capability, not a deployed or currently serving value.

## Rules

1. If Swift or Python names a PostHog key, the PostHog row must exist. A kill
   row is armed-but-off only when it is **active with a single 0% rollout
   group**; an inactive or absent row reads as unknown, and a missing kill
   row cannot disarm a bad Beta.
2. If a PostHog row exists and no code reads it for enablement, delete it
   and put the name in `retired:` so the checker fails on reintroduction.
3. Kill switches for Beta-by-default features must exist in PostHog as an
   active row with one 0% rollout group, so a bad Beta can be disarmed
   without a build.
4. Do not put fleet-wide backend switches in PostHog.
5. Do not put Beta-vs-stable enablement in PostHog person properties.
   `update_channel` was measured unreliable (person-side channel null or
   `stable` for most Beta installs). Bundle identity is the authority.

`BetaDogfoodRollout` is the shared client shape: non-production requires an
explicit `OMI_FORCE_*=1` (except where noted), Beta is on unless the kill is
true, stable is on only when the enable flag is true.

## Running experiments

Every running experiment links its preregistration doc. `decision: kill`
entries are exempt: they are queued for removal, not running.

| key | terminal | owner | prereg | review_by |
| --- | --- | --- | --- | --- |
| `onboarding-trial-paywall-after-connect` | undecided | Goal: Conversion | [product/experiments/onboarding-trial-paywall-after-connect.md](../../product/experiments/onboarding-trial-paywall-after-connect.md) | 2026-12-16 |

## Overdue for a decision

None as of 2026-11-30.

## Flags

`_base`, `dev`, and `prod` show declared literals from `runtime_env`
(`dev`/`prod` are `_base` inheritance plus the environment overlay). Chart
values and deploy-action env overlays appear as extra sources suffixed
`(chart)` and `(action)` and never mask runtime
differences; differing values list their hosts. A declaration without a
literal (`config_map`, `env_var`, `secret`, `valueFrom`) counts as declared,
and an explicit empty literal renders as `''`.

### experiment

| key | summary | surfaces | kind | fail | _base | dev | prod | PostHog row | decision | terminal | review_by | owner |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `onboarding-trial-paywall-after-connect` | Mobile first-run onboarding experiment, dormant and not ready to enable: the app ignores this rule until a build turns on OnboardingTrialPaywallPlacement.enrollmentBuilt (false today). In a build with it, an account this rule enrolls is split 50/50 on the phone; one half gets the trial paywall and its 30-day downsell when the reader leaves the Connect step, paired or not, the other half keeps them right after sign-up as the measured control. Same page, prices and onboarding source. Default off; absent, inactive or false enrolls nobody and keeps the sign-up order | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-16 | Goal: Conversion |

### rollout

| key | summary | surfaces | kind | fail | _base | dev | prod | PostHog row | decision | terminal | review_by | owner |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `custody_durable_audio_release` | Eligible phone WAL enters synced retention on complete durable original and manifest coverage with a matching local frame audit | mobile | posthog | closed | — | — | — | expected (enable) | pending | undecided | 2026-12-07 | mobile-custody |
| `early_title_icon` | Home lists an ended conversation with its title and emoji as soon as the server has fixed them (title_locked), while the summary is still being written. Absent or false: Home lists completed rows only and shows Processing until the summary is stored. | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-09 | Goal: Pipeline |
| `end_button_by_device` | The live v3 conversation carries the app install behind its latest speech (v3_capture_device_id) and the app offers End on a conversation this phone feeds whatever its listening connection carries. Absent or false: the field is neither written nor served and only the listening session decides. | mobile, backend | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-09 | Goal: Pipeline |
| `end_checkpoint` | Every End (End Conversation, Finish, Wrap Up, a pendant double-tap) is a barrier in the audio: the phone sends its last pre-End audio, then an end_checkpoint frame on the live socket (or seals, tags and uploads the batch file holding it), and the End request carries X-Omi-End-Id / X-Omi-End-Lane so the server finalizes once that audio is transcribed (bounded 5 s live, 30 s batch). Absent or false: the End finalizes with whatever the server already has. | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-14 | Goal: Pipeline |
| `end_open_conversation` | Ending a conversation (End, Finish, Wrap Up, record stop, pendant double-tap) seals the phone file being written and sends the End time; the server stores an owner-level cut there, starts a new v3 conversation at it at once, and joins speech recorded before the cut that lands later to the ended conversation. An End whose speech has no stored text yet does not wait for it when it carries live words (live_tail, sent only under live_words_cascade): the builder pass that End wakes writes the ended conversation as an ordinary user-ended row with no transcript, its notes come from the live words alone, stored text that lands later joins the same conversation and owes one more notes pass, and until then the row owes no conversation-created delivery (backend/utils/conversations/v3/end_record.py). Absent or false keeps the End of the listening session's recording only. An End with no stored text then waits for it. | mobile, backend | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-09 | Goal: Pipeline |
| `fast_end_feedback` | After an End the app holds two waiting requests (GET /v1/conversations/{id}/summary/wait) that return when the conversation is committed with its outline and when its summary is stored; the server shows the row as done as soon as the summary is stored and publishes a wake at both steps. Absent or false: the app learns both from its existing polls and the path is a 404. | mobile, backend | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-09 | Goal: Pipeline |
| `instant_live_text` | The phone's own recognised lines show under a conversation this phone feeds and Home's Listening row returns on words spoken after an End; on the server a speech write whose grouping wake is refused enqueues one follow-up task in its 15 s slot, and a batch-only phone session streams to the live provider while the app reports its transcript on screen. Absent or false: none of the three. | mobile, backend | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-09 | Goal: Pipeline |
| `live_words_cascade` | Needs vendor_recognizer_on_opened_app and, for the End parts, end_open_conversation. The grey live words show the live provider's words where it has them and the phone's own recogniser's only where it has none; a grey word stays until a stored line covers its moment or it is five minutes old; an End cuts the live words at the End instant; and the End request carries the live provider's words for the ended conversation (live_tail; never the phone's own recogniser's), which the backend keeps encrypted with the stored End and adds, less what stored text covers, to that conversation's notes prompt. Absent or false: the phone's recogniser comes first, an End leaves the live words alone, live_tail is dropped unread and the notes prompt is the transcript alone. | mobile, backend | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-10 | Goal: Pipeline |
| `mobile-batch-file-cap-smaller` | Phone batch files written by the mobile Standard batch route seal at 15 seconds instead of 60; false or absent keeps the 60-second cap | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-08 | Goal: Pipeline |
| `mobile-batch-upload-hold` | Hold sealed mobile Standard batch audio for up to 300 seconds in the background or with live preview, and 60 seconds in the foreground without live preview | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-09 | Goal: Margin |
| `mobile-experimental-design` | Mobile experimental design: frosted floating controls with a soft shadow at the bottom of Home and of the conversation page (the page-coloured block under them left out or softened), conversation rows without a card, with a larger icon tile, title and subtitle; top-bar buttons grouped on the same frosted surface; and on the conversation page capsule tabs, a header that scrolls with the content, a transparent top bar, and a press-and-hold menu on transcript lines (Select, Name Speaker, Copy) in place of the heading chip. Default off; also a Developer Settings toggle (Experimental Design) that turns it on for one phone | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-11 | Nizarius |
| `mobile-session-replay` | Mobile PostHog session replay, unmasked (frames show the screen as the user sees it); Omi-store boolean in new clients, proposed 5% plus internal UID list, default off. Never records with product analytics off, in App Review (subscription UI hidden; sandbox-receipt installs wait for that answer) or in the background | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-11-25 | nik |
| `no_live_player` | The conversation page of a conversation still in progress shows no audio player: its bar is Ask Omi and, where it applies, End Conversation; a tap on a transcript line does not seek and no audio is loaded. The player returns when the conversation ends. Absent or false: the Transcript tab shows the player over the audio saved so far. | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-10 | Goal: Pipeline |
| `receipt_finished_note` | With receipt_long_poll. A finished upload job leaves a note in Redis for an hour, written before its wake, and the receipts wait reads job state only for a job a note or a wake names; an expired wait answers without reading anything. The app status-polls a job the wait covers once a minute as a backstop. Absent or false: every start, wake and expiry of a wait re-reads every listed job. | mobile, backend | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-09 | Goal: Pipeline |
| `receipt_long_poll` | While foregrounded the app holds one waiting request (POST /v2/sync-local-files/receipts/wait) that reports finished upload jobs, and those jobs leave per-job status polling; a finished job publishes a wake. Absent or false: status polling only and the path is a 404. | mobile, backend | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-09 | Goal: Pipeline |
| `title_at_end` | An open conversation is not named before it ends: the backend skips the live-title step (one model call once an open conversation holds three minutes of speech) and the app shows Listening on Home and on the page for any conversation still in progress. The outline names the conversation when it ends. Absent or false: CONVERSATIONS_V3_LIVE_TITLE alone decides and a live title shows while the conversation is open. | mobile, backend | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-10 | Goal: Pipeline |
| `vendor_recognizer_on_opened_app` | While the app is in front and capturing, the phone's own recogniser runs with or without the server grant and a copy of the audio goes to WebSocket /v4/live-words for display-only words from the live provider; every screen shows one merged list. Nothing is stored and batch stays the transcript. Absent or false: the endpoint refuses and the app opens no display connection. | mobile, backend | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-12-09 | Goal: Pipeline |

### ops_kill

| key | summary | surfaces | kind | fail | _base | dev | prod | PostHog row | decision | terminal | review_by | owner |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `client_telemetry_posthog_retirement` | Kill switch that stops moved infrastructure telemetry on PostHog after parity; desktop_health_event and connection-balance events are structurally exempt | macos | posthog | inverted | — | — | — | absent (enable) | keep | keep | — | auditfix |
| `desktop-rating-prompt-disabled` | Stop the rating prompt | macos | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | unowned |
| `free-tier-kill-switch-v1` | Remote free-tier stop | macos | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | unowned |
| `mobile-battery-display-guard-off` | True shows every Omi battery percentage exactly as the pendant reports it; false or absent keeps hiding unbelievable readings (low while charging, stuck near-empty after a charge or on first pairing) | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | mobile-device |
| `mobile-free-tier-on-device-stt-disabled` | Stop live on-device transcription once a plan's cloud minutes are spent (S17 SttModeResolver); false or absent keeps it on, so at-cap users transcribe on the phone instead of the held Omi socket | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | free-tier-on-device |
| `mobile-local-preview-disabled` | Stop the iOS and Android clients declaring local_preview=enabled on /v4/listen; false or absent keeps the on-device live preview request on for batch-lane sessions | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | auditfix |
| `mobile-on-device-runner-disabled` | Stop the on-device runner (the phone-only transcription queue for drained pendant audio of on-device STT users and opted-in overflow audio, with its model setup, schedule, queue banner and provenance; live on-device STT is unaffected); false or absent keeps it on | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | free-tier-on-device |
| `mobile-pendant-independent-ring-drain` | Default-on independent ring drain for pendants on firmware 3.0.20 or later. Explicit false selects the legacy upload-coordinated ring download; missing or unreadable keeps independent drain on. | mobile | posthog | open | — | — | — | absent (enable) | keep | keep | — | Goal: Pipeline |
| `mobile-phone-first-disabled` | Stop the phone-first free tier on the app: no X-Omi-Phone-First header on sync uploads and the subscription read, so over-allowance uploads are parked in the cloud as before; false or absent keeps it on | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | free-tier-on-device |
| `mobile-speech-analyzer-disabled` | Force existing iOS freemium fallback to SFSpeech; false or absent selects SpeechAnalyzer on supported iOS 26 devices/locales | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | auditfix |
| `mobile-wal-delta-index-off` | True makes the iOS and Android clients save the WAL recording index through the pre-delta full-snapshot writer; false or absent keeps the delta index worker on | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | auditfix |
| `mobile-wal-source-positions-off` | Disable new source-position metadata on sealed WALs and uploads | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | Goal: Pipeline |
| `negative_feedback_remediation_kill` | Stop negative-feedback remediation on macOS | macos | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | unowned |
| `pendant_stop_question_off` | True suppresses the in-app pendant-stop question. False, absent or unreadable keeps it on. | mobile | posthog | open | — | — | — | absent (kill) | keep | keep | — | Goal: Churn |
| `screen_activity_lossless_sync_kill` | Lossless screen sync stop | macos | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | auditfix |
| `screen_task_jev_gate` | Default-on screen OCR text dedupe gate using Jev; explicit false is the kill switch; flag read failures keep it on | macos | posthog | open | — | — | — | expected (enable) | keep | keep | — | auditfix |

### config_switch

| key | summary | surfaces | kind | fail | _base | dev | prod | PostHog row | decision | terminal | review_by | owner |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `VITE_ENABLE_GMAIL_SESSION` | Keep shipped Gmail session integration enabled | windows | build_define | open | — | — | — | — | keep | keep | — | unowned |
| `X-Omi-Memory-Default-Delete-Supported` | Indicate default-memory deletion support | backend, macos | server_capability | closed | — | — | — | — | keep | keep | — | unowned |
| `X-Omi-Memory-Device-Scope-Supported` | Indicate device-scoped memory query support | backend, macos, windows | server_capability | closed | — | — | — | — | keep | keep | — | unowned |
| `device_dropoff_telemetry_off` | True omits the pendant drop-off fields (gap cause, battery before the gap, failed reconnects, connected-without-audio split, inferred charging) from Mobile Device Health Daily and keeps schema_version 2; absent, false or unreadable keeps them | mobile | posthog | open | — | — | — | absent (kill) | keep | keep | — | Goal: Churn |
| `mobile-chat-apps-all-channels` | Omi store only: private chat channel endpoints for David; prevents the public Telegram rule from exposing iMessage/WhatsApp. Default off, explicit allowlist only; backend channel admission remains authoritative | mobile | posthog | closed | — | — | — | absent (enable) | keep | keep | — | auditfix |
| `orphan_audio_reclaim_off` | Only resolved false permits foreground aged orphan reclaim; true, unknown or unreadable retains all files | mobile | posthog | closed | — | — | — | expected (kill) | keep | keep | — | mobile-custody |
| `orphan_audio_recovery_off` | True stops non-destructive foreground orphan audio adoption; unknown or false keeps recovery on | mobile | posthog | open | — | — | — | expected (kill) | keep | keep | — | mobile-custody |
| `sync-backlog-fleet-snapshot` | Enables hourly offline-sync fleet snapshots for accounts admitted to the pilot. | mobile | posthog | closed | — | — | — | absent (enable) | keep | keep | — | Goal: Pipeline |
| `upload_end_marker_off` | True stops the phone sending the end-of-recording marker; absent, false or unreadable sends it | mobile | posthog | open | — | — | — | absent (kill) | keep | keep | — | lifecycle-owner |
| `watch_copy_dedupe_off` | True keeps and uploads Watch recovery copies; false deduplicates copies covered at least 95% by server-reachable live custody | mobile | posthog | closed | — | — | — | expected (kill) | keep | keep | — | uicleanup |

## Rollout ramp plans

| key | cohorts | clean metric | expander | done_by |
| --- | --- | --- | --- | --- |
| `custody_durable_audio_release` | 24h shadow → internal devices → 1% → 10% → 50% → 100% | Positive independent per-frame audits, zero disagreements and zero releases without durable audio. Missing audit evidence holds the cohort. | Goal: Margin owner | 2026-12-07 |
| `early_title_icon` | internal accounts (allow list) → 5% → 25% → 100% | End to title shown seconds on admitted accounts, no rise in Home list errors or blank rows | Goal: Pipeline owner | 2026-12-09 |
| `end_button_by_device` | internal accounts (allow list) → 5% → 25% → 100% | Share of Ends sent from the open-conversation button on admitted accounts, End requests answered 404, no rise in conversations ended on another device | Goal: Pipeline owner | 2026-12-09 |
| `end_checkpoint` | internal accounts (allow list) → 5% → 25% → 100% | First-finalize transcript covers the pre-End audio (end_finalize_completeness) with no rise in End latency beyond the bounded wait or in End failures | Goal: Pipeline owner | 2026-12-14 |
| `end_open_conversation` | internal accounts (allow list) → 5% → 25% → 100% | Share of Ends answered pending that close at the End time, End to conversation committed seconds, v3 reconcile blocked and raced shares, rewritten summaries per ended conversation | Goal: Pipeline owner | 2026-12-09 |
| `fast_end_feedback` | internal accounts (allow list) → 5% → 25% → 100% | End to title shown and End to summary shown seconds on admitted accounts, summary/wait timeout share, Redis publish errors, no rise in v3 processing failures | Goal: Pipeline owner | 2026-12-09 |
| `instant_live_text` | internal accounts (allow list) → 5% → 25% → 100% | Speech to first text shown seconds on admitted accounts, follow-up grouping tasks per speech write, watched provider stream seconds per captured hour | Goal: Pipeline owner | 2026-12-09 |
| `live_words_cascade` | internal accounts (allow list) → 5% → 25% → 100% | Share of user-ended conversations whose notes are written once (no late rewrite) on admitted accounts, End to summary shown seconds, v3 processing failures unchanged, stored transcripts unchanged | Goal: Pipeline owner | 2026-12-10 |
| `mobile-batch-file-cap-smaller` | internal devices → 1% → 10% → 50% → 100% | Batch units per captured audio hour and Firestore reads and writes per unit stay within the expected rise for the cohort; sync upload refusal share and the phone's stale-file reports (Local WAL Stuck) do not rise; capture end to transcript written into the conversation does not regress. | Goal: Pipeline owner | 2026-12-08 |
| `mobile-batch-upload-hold` | iOS 0% → iOS 5% (2 h with the SCA-3891 guard clean) → iOS 100% → Android joins at 100% after its Play build receipt (David 2026-11-28 01:40Z) | SCA-3891 cut guard. Roll back if p90 transcript lateness exceeds the hold window plus five minutes in any state, or on any lost-audio or custody alarm. | Release owner with Margin GO | 2026-12-09 |
| `mobile-experimental-design` | internal accounts (allow list) → 5% → 25% → 100% | No rise in slow frames on Home and the conversation page (lag recorder) or in rage taps on the footer controls in the cohort; crash-free rate unchanged | Nizarius | 2026-12-11 |
| `mobile-session-replay` | internal test identities → 20% of new device owners during onboarding → 50% of new device owners | Stored frames match the device screen in sampled recordings; no rise in slow frames (lag recorder) or crash-free rate in the cohort; recording volume within the PostHog replay budget | nik | 2026-11-25 |
| `no_live_player` | internal accounts (allow list) → 5% → 25% → 100% | No rise in conversation page errors on admitted accounts; playback starts on ended conversations as before | Goal: Pipeline owner | 2026-12-10 |
| `orphan_audio_reclaim_off` | David device → whole fleet within one week | Census unreferenced count falls by exactly deleted count; missing-recording reports do not rise | mobile custody lead | 2026-11-24 |
| `receipt_finished_note` | internal accounts (allow list) → 5% → 25% → 100% | Job-status reads per receipts wait and per upload job on admitted accounts against status polling, upload finished to receipt seen seconds, share of finished uploads found by the backstop poll instead of the wait | Goal: Pipeline owner | 2026-12-09 |
| `receipt_long_poll` | internal accounts (allow list) → 5% → 25% → 100% | Upload finished to receipt seen seconds on admitted accounts, Firestore reads per upload job by the receipt path against status polling, receipts/wait 429 share | Goal: Pipeline owner | 2026-12-09 |
| `title_at_end` | internal accounts (allow list) → 5% → 25% → 100% | Share of ended conversations with a title unchanged on admitted accounts; live-title model calls fall to zero for them; no rise in v3 processing failures | Goal: Pipeline owner | 2026-12-10 |
| `vendor_recognizer_on_opened_app` | internal accounts (allow list) → 5% → 25% → 100% | Live provider seconds per captured hour on admitted accounts, share of in-front capture time with words shown, display connections closed by error, no change in stored transcripts | Goal: Pipeline owner | 2026-12-09 |

## Undeclared env flags

None.

## Not feature flags

Do not list these as rollout flags:

- Flutter `OmiFeatures` hardware capability bits.
- Integration-nudge UserDefaults opt-out (per-user preference, not a remote gate).
- Local process overrides (`OMI_FORCE_*` and the bucket-pipeline
  `OMI_FORCE_BUCKET_*` / `OMI_FORCE_DWELL_REFRESH` /
  `OMI_FORCE_DEPARTURE_EVALUATION` / `OMI_FORCE_FACT_WRITE_POLICY` knobs).
  Most are dev-only controls, but some (e.g. `OMI_FORCE_CLOUD_STT`,
  `OMI_FORCE_NOTCH`) are deliberately honored by shipped builds. Either way
  the `ignore:` row records the classification as a visible decision: local
  environment data, never remote rollout authority.

The registry `ignore:` block names every other intentional non-flag with its
reason:

| Key | Reason | owner | decision | review_by | notes |
| --- | --- | --- | --- | --- | --- |
| `RECORD_TOKEN_LEASE_SECONDS` | Lease timing parameter, default 3600 seconds; bounded to 1800-7200; mode owns rollback | — | — | — | — |
| `RECORD_TOKEN_LEASE_DEPLOYED_AT` | Shared serve-enable epoch for bounded stock-token seed; missing epoch preserves the legacy producer fence | — | — | — | — |
| `K_REVISION` | Cloud Run revision identity for process-local discovery phase, not a behavior flag | — | — | — | — |
| `DD_TRACE_ENABLED` | Datadog telemetry instrumentation switch, not a product behavior flag | — | — | — | — |
| `DD_LOGS_ENABLED` | Datadog telemetry log routing switch, not a product behavior flag | — | — | — | — |
| `OMI_FORCE_CONTEXT_BUCKETS` | Local-only dev override, not shipped remote authority | — | — | — | — |
| `OMI_FORCE_BUCKET_RETRIEVAL` | Local-only dev override, not shipped remote authority | — | — | — | — |
| `OMI_FORCE_BUCKET_DESTINATIONS` | Local-only dev override, not shipped remote authority | — | — | — | — |
| `OMI_FORCE_BUCKET_WORKSTREAMS` | Local-only dev override, not shipped remote authority | — | — | — | — |
| `OMI_FORCE_BUCKET_CANDIDATES` | Local-only dev override, not shipped remote authority | — | — | — | — |
| `OMI_FORCE_LOSSLESS_SCREEN_SYNC` | Local-only dev override, not shipped remote authority | — | — | — | — |
| `OMI_FORCE_DWELL_REFRESH` | Local-only dev override, not shipped remote authority | — | — | — | — |
| `OMI_FORCE_DEPARTURE_EVALUATION` | Local-only dev override, not shipped remote authority | — | — | — | — |
| `OMI_FORCE_FACT_WRITE_POLICY` | Local-only dev override, not shipped remote authority | — | — | — | — |
| `OMI_FORCE_CANONICAL_MEMORY_ATLAS` | Local-only dev brain-map override retained while the legacy fallback remains | — | — | — | — |
| `OMI_FORCE_INTERJECT` | Local-only dev floating-card override, not remote rollout authority | — | — | — | — |
| `OMI_FORCE_NEGATIVE_FEEDBACK_REMEDIATION` | Local-only dev remediation override, not remote rollout authority | — | — | — | — |
| `OMI_FORCE_SYSTEM_CALENDAR_MEETING_CONTEXT` | Local-only dev calendar override, not remote rollout authority | — | — | — | — |
| `OMI_FORCE_ON_DEVICE_MEETING_IDENTITY` | Local-only dev meeting identity override, not remote rollout authority | — | — | — | — |
| `OMI_FORCE_NOTCH` | Local display override honored by shipped builds, not remote rollout authority | — | — | — | — |
| `OMI_FORCE_NO_NOTCH` | Local display override honored by shipped builds, not remote rollout authority | — | — | — | — |
| `OMI_FORCE_SYNTHESIS_FAIL` | Local QA fault-injection override honored by shipped builds, not remote rollout authority | — | — | — | — |
| `OMI_FORCE_CLOUD_STT` | Local override deliberately honored in shipped builds; not remote rollout authority | — | — | — | — |
| `OMI_LOCAL_EMBEDDINGS` | Local override deliberately honored in shipped builds; not remote rollout authority | — | — | — | — |
| `OMI_DISABLE_LOCAL_EMBEDDINGS` | Local incident override deliberately honored in shipped builds; not remote rollout authority | — | — | — | — |
| `OMI_DISABLE_LOCAL_INFERENCE` | Local incident override deliberately honored in shipped builds; not remote rollout authority | — | — | — | — |
| `freeTierLocalProcessing` | UserDefaults override deliberately honored in shipped builds; not remote rollout authority | — | — | — | — |
| `localEmbeddingsEnabled` | UserDefaults override deliberately honored in shipped builds; not remote rollout authority | auditfix | graduate | 2026-10-23 | Blocked on production local-embedding availability and fallback verification |
| `disableLocalInference` | UserDefaults override deliberately honored in shipped builds; not remote rollout authority | — | — | — | — |
| `forceCloudSTT` | UserDefaults override deliberately honored in shipped builds; not remote rollout authority | — | — | — | — |
| `meeting_note_screenshots_enabled` | Account-level screenshot consent, not remote rollout authority | auditfix | graduate | 2026-10-23 | Blocked on screen-frame consent and prod egress validation |
| `OMI_FREE_TIER_LOCAL_PROCESSING` | Environment override deliberately honored in shipped builds; not remote rollout authority | — | — | — | — |
| `OMI_FORCE_LOCAL_INFERENCE_ENGINE` | Local inference engine override deliberately honored in shipped builds | — | — | — | — |
| `forceLocalInferenceEngine` | UserDefaults inference engine override deliberately honored in shipped builds | — | — | — | — |
| `OMI_FORCE_LOCAL_EMBEDDING_ENGINE` | Local embedding engine override deliberately honored in shipped builds | — | — | — | — |
| `forceLocalEmbeddingEngine` | UserDefaults embedding engine override deliberately honored in shipped builds | — | — | — | — |
| `disableLocalEmbeddings` | UserDefaults embedding incident override deliberately honored in shipped builds | — | — | — | — |
| `OMI_LOCAL_INFERENCE_URL` | Local engine endpoint override deliberately honored in shipped builds, not rollout authority | — | — | — | — |
| `localInferenceServerURL` | UserDefaults local engine endpoint override deliberately honored in shipped builds | — | — | — | — |
| `OMI_LOCAL_INFERENCE_MODEL` | Local model choice deliberately honored in shipped builds, not rollout authority | — | — | — | — |
| `localInferenceModel` | UserDefaults local model choice deliberately honored in shipped builds | — | — | — | — |
| `OMI_LOCAL_INFERENCE_CONTEXT_TOKENS` | Local numeric tuning deliberately honored in shipped builds, not rollout authority | — | — | — | — |
| `localInferenceContextTokens` | UserDefaults local numeric tuning deliberately honored in shipped builds | — | — | — | — |
| `OMI_LOCAL_INFERENCE_TIMEOUT_SECONDS` | Local timeout deliberately honored in shipped builds, not rollout authority | — | — | — | — |
| `localInferenceTimeoutSeconds` | UserDefaults local timeout deliberately honored in shipped builds | — | — | — | — |
| `OMI_FORCE_PARAKEET_FAIL` | Local QA failure override, not remote rollout authority | — | — | — | — |
| `forceParakeetFail` | Local QA failure override, not remote rollout authority | — | — | — | — |
| `OMI_YOLO_MODE` | Local agent override restricted to non-production builds; not remote rollout authority | — | — | — | — |
| `PROVIDER_MODE` | Local offline provider harness, not a product flag | — | — | — | — |

## Retired names — do not reuse

Code was deleted but an external row may still exist. Names cover PostHog
keys, env switches, and shipped local preference keys; the sync reports live PostHog
leftovers as read-only delete candidates. Never re-read these names for
admission.

| Key | Retired | Reason |
| --- | --- | --- |
| `ACTION_ITEMS_V2_MODE` | 2026-12-01 | David ruled retire on 2026-11-17 and 2026-11-28 (card prod-shadows-settled-retire-the-dead). Default off since 2026-11-28; no production runtime ever set the mode or a serve cohort key, so every account got the legacy extractor. Code path deleted. |
| `ACTION_ITEMS_V2_MODE_SERVE_PERCENT` | 2026-12-01 | David ruled retire on 2026-11-17 and 2026-11-28 (card prod-shadows-settled-retire-the-dead). Default off since 2026-11-28; no production runtime ever set the mode or a serve cohort key, so every account got the legacy extractor. Code path deleted. |
| `ACTION_ITEMS_V2_MODE_SERVE_UID_SHA256S` | 2026-12-01 | David ruled retire on 2026-11-17 and 2026-11-28 (card prod-shadows-settled-retire-the-dead). Default off since 2026-11-28; no production runtime ever set the mode or a serve cohort key, so every account got the legacy extractor. Code path deleted. |
| `ACTION_ITEM_VALIDITY_MODE` | 2026-12-01 | David ruled retire on 2026-11-17 and 2026-11-28 (card prod-shadows-settled-retire-the-dead). Shadow-only since 2026-10-28 with no readout, default off since 2026-11-28; no production runtime ever set the mode or a serve cohort key. Code path deleted. |
| `ACTION_ITEM_VALIDITY_MODE_SERVE_PERCENT` | 2026-12-01 | David ruled retire on 2026-11-17 and 2026-11-28 (card prod-shadows-settled-retire-the-dead). Shadow-only since 2026-10-28 with no readout, default off since 2026-11-28; no production runtime ever set the mode or a serve cohort key. Code path deleted. |
| `ACTION_ITEM_VALIDITY_MODE_SERVE_UID_SHA256S` | 2026-12-01 | David ruled retire on 2026-11-17 and 2026-11-28 (card prod-shadows-settled-retire-the-dead). Shadow-only since 2026-10-28 with no readout, default off since 2026-11-28; no production runtime ever set the mode or a serve cohort key. Code path deleted. |
| `STT_VOCAB_MODE` | 2026-12-01 | David ruled retire on 2026-11-28 (card prod-shadows-settled-retire-the-dead); the approved owner-only serve pilot never ran. Default off since 2026-11-28; no production runtime ever set the mode or a cohort key, so no Soniox session carried context terms. Code path deleted. |
| `STT_VOCAB_MODE_SHADOW_PERCENT` | 2026-12-01 | David ruled retire on 2026-11-28 (card prod-shadows-settled-retire-the-dead); the approved owner-only serve pilot never ran. Default off since 2026-11-28; no production runtime ever set the mode or a cohort key, so no Soniox session carried context terms. Code path deleted. |
| `STT_VOCAB_MODE_SERVE_PERCENT` | 2026-12-01 | David ruled retire on 2026-11-28 (card prod-shadows-settled-retire-the-dead); the approved owner-only serve pilot never ran. Default off since 2026-11-28; no production runtime ever set the mode or a cohort key, so no Soniox session carried context terms. Code path deleted. |
| `STT_VOCAB_MODE_SERVE_UID_SHA256S` | 2026-12-01 | David ruled retire on 2026-11-28 (card prod-shadows-settled-retire-the-dead); the approved owner-only serve pilot never ran. Default off since 2026-11-28; no production runtime ever set the mode or a cohort key, so no Soniox session carried context terms. Code path deleted. |
| `onboarding-variant` | 2026-11-30 | Retired per the existing graduate decision; the shipped pocket onboarding arm is now unconditional. |
| `SONIOX_ORDERED_FINALIZE` | 2026-11-23 | SCA-3889 retired the Soniox ordered-finalize runtime reader in #26136. Reserve the name so live configuration adoption cannot restore the binding. |
| `clients_boundary_evidence` | 2026-11-30 | Retired per the existing kill decision; additive desktop boundary evidence remains off. |
| `DREAM_HUNT_BACKOFF_MODE` | 2026-11-22 | SCA-3686: Nov 17 retirement ruling; Nov 22 serving readback confirmed shadow defaults and no serving cohort. |
| `DREAM_HUNT_BACKOFF_MODE_SERVE_PERCENT` | 2026-11-22 | SCA-3686: Nov 17 retirement ruling; Nov 22 serving readback confirmed shadow defaults and no serving cohort. |
| `DREAM_MATERIAL_BUDGET_MODE` | 2026-11-22 | SCA-3686: Nov 17 retirement ruling; Nov 22 serving readback confirmed shadow defaults and no serving cohort. |
| `DREAM_MATERIAL_BUDGET_MODE_SERVE_PERCENT` | 2026-11-22 | SCA-3686: Nov 17 retirement ruling; Nov 22 serving readback confirmed shadow defaults and no serving cohort. |
| `DREAM_PRESCAN_MODE` | 2026-11-22 | SCA-3686: Nov 17 retirement ruling; Nov 22 serving readback confirmed shadow defaults and no serving cohort. |
| `DREAM_PRESCAN_MODE_SERVE_PERCENT` | 2026-11-22 | SCA-3686: Nov 17 retirement ruling; Nov 22 serving readback confirmed shadow defaults and no serving cohort. |
| `DREAM_IDLE_SKIP_MODE_SERVE_PERCENT` | 2026-11-22 | SCA-3686: idle-skip was off on the serving fleet and defaults off. |
| `DREAM_IDLE_SKIP_MODE` | 2026-11-22 | SCA-3686: idle-skip was off on the serving fleet and defaults off. |
| `AUDIO_ARCHIVE_SEPARATE_MERGE_ENABLED` | 2026-11-22 | David 2026-11-17 quality-ladder flag docket: retire the never-provisioned separate merge phase (SCA-3691); false on every committed serving surface (composed prod/dev manifest, listen and pusher charts) and no separate merge worker exists |
| `AUDIO_MERGE_WORKER_URL` | 2026-11-22 | David 2026-11-17 quality-ladder flag docket: retire with AUDIO_ARCHIVE_SEPARATE_MERGE_ENABLED (SCA-3691); empty on every committed serving surface and AUDIO_MERGE_HANDLER_URL already covers dispatch |
| `EPISODE_BOUNDARIES_MODE` | 2026-11-22 | PR #26010: episode-only boundary selection retired; shared evidence sampling and calendar polling retained. |
| `EPISODE_BOUNDARIES_MODE_SERVE_PERCENT` | 2026-11-22 | PR #26010: episode-only boundary selection retired; shared evidence sampling and calendar polling retained. |
| `EPISODE_BOUNDARIES_MODE_SERVE_UID_SHA256S` | 2026-11-22 | PR #26010: episode-only boundary selection retired; shared evidence sampling and calendar polling retained. |
| `EPISODE_BOUNDARIES_MODE_SHADOW_PERCENT` | 2026-11-22 | PR #26010: episode-only boundary selection retired; shared evidence sampling and calendar polling retained. |
| `PARAKEET_WINDOW_DIARIZATION` | 2026-11-22 | DEC-BTR-001, PR #26014: live gate removed; offline qualification explicitly selects embeddings. |
| `SONIOX_ELAPSED_AXIS` | 2026-11-22 | DEC-STT-006, PR #26014: elapsed shadow removed; compact accepted-send placement retained. |
| `STT_RESILIENT_RECONNECT` | 2026-11-22 | DEC-STT-005, PR #26014: dedicated ring removed; shared replay and recovery retained. |
| `TRANSCRIPTION_FINAL_PASS_VAD_COMPACTION_ENABLED` | 2026-11-22 | SCA-3682 pipeline docket 2026-11-22: kill at its kill value; prod unset (off) on every reader since 2026-10-15 creation |
| `client_telemetry_transport_shadow` | 2026-11-30 | Retired at the approved current default off; the client telemetry transport shadow stays disabled. |
| `custody_capture_committed_release` | 2026-11-30 | Retired per the existing kill decision; capture-committed release remains off and transcript coverage stays authoritative. |
| `desktop-contextual-upsells` | 2026-11-30 | Retired at the approved current default off; desktop contextual upsells stay disabled. |
| `desktop-plan-storefront` | 2026-11-30 | Retired at the approved current default off; the desktop backend-driven storefront stays disabled. |
| `mobile-chat-apps` | 2026-11-30 | Retired at the approved current default off; the mobile Chat Apps entry stays disabled. |
| `mobile-contextual-upsells` | 2026-11-30 | Retired at the approved current default off; mobile contextual upsells stay disabled. |
| `mobile-on-device-overflow` | 2026-11-30 | Retired at the approved current default off; mobile on-device overflow stays disabled. |
| `mobile-plan-storefront` | 2026-11-30 | Retired at the approved current default off; the mobile backend-driven storefront stays disabled. |
| `onboarding-setup-rating-prompt` | 2026-11-30 | Retired per the existing kill decision at its current default off; the setup rating page stays disabled. |
| `paywall-variant` | 2026-11-30 | Retired per the existing graduate decision; the shipped trial paywall arm is now unconditional. |
| `screen_activity_lossless_sync` | 2026-11-30 | Retired per the existing graduate decision; lossless screen sync is production-on while the kill switch and local off override remain. |
| `summary-generation-v2` | 2026-11-30 | Retired at the approved current default off; the conversation summary redesign stays disabled. |
| `AUDIO_ARCHIVE_UID_ALLOWLIST` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod nonempty one-member allowlist (moved to injected cohort) on every reader at 2026-11-09 03:20Z |
| `AUDIO_CANONICAL_PACKING_ENABLED` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod unset (code default) on every reader at 2026-11-09 03:20Z |
| `BATCH_PIPELINE_SHADOW_LANGUAGE_ONLY` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod false on every reader at 2026-11-09 03:20Z |
| `BATCH_PIPELINE_SHORT_SPEECH_SINGLE_ENABLED` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod false on every reader at 2026-11-09 03:20Z |
| `CAPTURE_SHARED_SPEECH_MODE` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod off on every reader at 2026-11-09 03:20Z |
| `CAPTURE_SHARED_SPEECH_PERCENT` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod 0 on every reader at 2026-11-09 03:20Z |
| `CAPTURE_SHARED_SPEECH_UID_ALLOWLIST` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod unset (empty default) on every reader at 2026-11-09 03:20Z |
| `CONVERSATION_NOTES_AGENT_UID_ALLOWLIST` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod unset (empty default) on every reader at 2026-11-09 03:20Z |
| `DREAM_HISTORY_COMPACT_MODE` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod unset (code default) on every reader at 2026-11-09 03:20Z |
| `DREAM_HISTORY_COMPACT_MODE_SERVE_PERCENT` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod unset (code default) on every reader at 2026-11-09 03:20Z |
| `DREAM_LIBERAL_VERIFIER_MODE` | 2026-11-09 | David flag docket 2026-11-09 (ruling 4): retire ; prod unset (code default) on every reader at 2026-11-09 03:20Z |
| `DREAM_LIBERAL_VERIFIER_MODE_SERVE_PERCENT` | 2026-11-09 | David flag docket 2026-11-09 (ruling 4): retire ; prod unset (code default) on every reader at 2026-11-09 03:20Z |
| `FIRST_SUMMARY_UID_ALLOWLIST` | 2026-11-09 | David flag docket 2026-11-09 (ruling 3): retire ; prod redundant at 100 percent (one-member env exception removed together with its dead cohort) on every reader at 2026-11-09 03:20Z |
| `LADDER_V1_BUDGET_ENFORCEMENT_ENABLED` | 2026-11-09 | David flag docket 2026-11-09 (ruling 7): retire ; prod false on every reader at 2026-11-09 03:20Z |
| `LIVE_CAPTURE_WINDOW_RETENTION` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod false on every reader at 2026-11-09 03:20Z |
| `LIVE_CAPTURE_WINDOW_STRICT_PROJECTION` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod false on every reader at 2026-11-09 03:20Z |
| `MEETING_NOTES_EPISODE_C6_TIMEOUT_SECONDS` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod unset (default 180 seconds; no serving consumer) on every reader at 2026-11-09 03:20Z |
| `MEETING_NOTES_EPISODE_CLAIMS_ENABLED` | 2026-11-09 | lead2 ad1268: retire; prod false on every reader at 2026-11-09 03:20Z |
| `MEETING_NOTES_EPISODE_TIERED_ENABLED` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod unset (default true; no serving consumer) on every reader at 2026-11-09 03:20Z |
| `MEETING_NOTES_EPISODE_TIER_MIN_SOURCE_KINDS` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod unset (default 2; no serving consumer) on every reader at 2026-11-09 03:20Z |
| `MEETING_NOTES_EPISODE_TIER_MIN_WORDS` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod unset (default 1500; no serving consumer) on every reader at 2026-11-09 03:20Z |
| `MEETING_NOTES_EPISODE_WRITER_TIMEOUT_SECONDS` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod unset (default 120 seconds; no serving consumer) on every reader at 2026-11-09 03:20Z |
| `MEMORY_L1_OWNER_NEUTRAL_PREFIX_ENABLED` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod unset (code default) on every reader at 2026-11-09 03:20Z |
| `MOBILE_STANDARD_BATCH_UIDS` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod nonempty one-member allowlist (moved to injected cohort) on every reader at 2026-11-09 03:20Z |
| `PARAKEET_WINDOW_DEADLINE_CUT_ENABLED` | 2026-11-09 | David flag docket 2026-11-09 (ruling 2): retire ; prod false on every reader at 2026-11-09 03:20Z |
| `REPEAT_WORK_LLM_VERSION` | 2026-11-09 | David flag docket 2026-11-09: dependent configuration of the retired revision reuse path; no serving reader remains. |
| `REPEAT_WORK_REVISION_ENABLED` | 2026-11-09 | David flag docket 2026-11-09 (ruling 3): retire ; prod unset (code default) on every reader at 2026-11-09 03:20Z |
| `SPEAKER_GROUPING_MODE` | 2026-11-09 | David flag docket 2026-11-09 (ruling 4): retire ; prod incumbent on every reader at 2026-11-09 03:20Z |
| `STT_LANGUAGE_HINTS_MODE` | 2026-11-09 | David flag docket 2026-11-09 (ruling 4): retire ; prod unset (code default) on every reader at 2026-11-09 03:20Z |
| `STT_LANGUAGE_HINTS_MODE_SERVE_PERCENT` | 2026-11-09 | David flag docket 2026-11-09 (ruling 4): retire ; prod unset (code default) on every reader at 2026-11-09 03:20Z |
| `STT_LANGUAGE_HINTS_MODE_SERVE_UID_SHA256S` | 2026-11-09 | David flag docket 2026-11-09 (ruling 4): retire ; prod unset (code default) on every reader at 2026-11-09 03:20Z |
| `STT_MULTI_LANGUAGE_HINTS` | 2026-11-09 | Graduate: true everywhere since 2026-09-27; prod true on every reader at 2026-11-09 03:20Z |
| `SYNC_EMPTY_MULTILINGUAL_RECOVERY_ENABLED` | 2026-11-09 | David flag docket 2026-11-09 (ruling 6): retire ; prod false on every reader at 2026-11-09 03:20Z |
| `DREAM_NO_PROGRESS_STOP_MODE` | 2026-11-09 | lead2 ad1268 (a/b); recorded kill decision, off in the serving snapshot and explicit code default; remove the dead no-progress path. |
| `DREAM_NO_PROGRESS_STOP_MODE_SERVE_PERCENT` | 2026-11-09 | lead2 ad1268 (a/b); recorded kill decision, off in the serving snapshot and explicit code default; remove the dead no-progress path. |
| `SYNC_BACKFILL_INFLIGHT_LIMIT` | 2026-11-08 | Counted seed slot replaced by PROJECTION_DRAIN_LIVE_TARGET_BACKOFF. Only reader fed unused try_acquire_backfill_slot; C6 retired the v1 caller and v2 does not acquire Redis admission slots. Registry already specified removal with C6. Legacy token-fenced release and daily-cap controls remain. |
| `SYNC_LINEAGE_S1_REQUIRED` | 2026-10-20 | David 2026-10-20, DEC-SYN-005 graduate |
| `SYNC_ASSIGNMENT_RECOVERY_ENABLED` | 2026-10-20 | David 2026-10-20, DEC-SYN-007 graduate |
| `CAPTURE_EVIDENCE_V1_DARK_WRITE` | 2026-10-20 | David 2026-10-20, DEC-SYN-008 graduate |
| `LISTEN_COMMITTED_CAPTURE_COVERAGE_ENABLED` | 2026-10-20 | David 2026-10-20, DEC-SYN-009 graduate |
| `AUDIO_TIMELINE_SPANS` | 2026-10-20 | David 2026-10-20, DEC-SYN-010 graduate |
| `TRANSLATION_PROFILE_GATE_ENABLED` | 2026-10-20 | David 2026-10-20, DEC-TRN-001 graduate: translation behavior is unconditional. |
| `TRANSLATION_OUTPUT_GUARD_ENABLED` | 2026-10-20 | David 2026-10-20, DEC-TRN-001 graduate: translation behavior is unconditional. |
| `TRANSLATION_DEMAND_SHADOW_ENABLED` | 2026-10-20 | David 2026-10-20, DEC-TRN-002 kill: translation behavior is unconditional. |
| `TRANSLATION_DEMAND_LEASE_V1_ENABLED` | 2026-10-20 | David 2026-10-20, DEC-TRN-005 graduate: translation behavior is unconditional. |
| `TRANSLATION_ONDEMAND_GEMINI_ENABLED` | 2026-10-20 | David 2026-10-20, DEC-TRN-004 graduate: translation behavior is unconditional. |
| `TRANSLATION_ONDEMAND_COHORT_PERCENT` | 2026-10-20 | David 2026-10-20, DEC-TRN-003 graduate: translation behavior is unconditional. |
| `TRANSLATION_ONDEMAND_UID_ALLOWLIST` | 2026-10-20 | David 2026-10-20, DEC-TRN-003 graduate: translation behavior is unconditional. |
| `FREE_TIER_EMERGENCY_STOP` | 2026-10-19 | No surviving backend consumer after memory-suppression retirement and ladder/client processing fold. |
| `negative_feedback_remediation` | 2026-10-18 | David 2026-10-18, DEC-MEM-003: graduate negative-feedback remediation for all macOS users; retain only the permanent kill switch. |
| `MEMORY_BELIEF_AUTOMATION_PAUSED` | 2026-10-18 | David 2026-10-18, DEC-MEM-001: remove belief-model admission, currency, and automation controls. |
| `CONVERSATION_CALENDAR_CONTEXT_READ_ENABLED` | 2026-10-18 | David 2026-10-18, DEC-MTGCTX-002: graduated the calendar-context read unconditionally. |
| `CONVERSATION_OCR_CONTEXT_ENABLED` | 2026-10-18 | David 2026-10-18, DEC-MTGCTX-003: graduated the OCR meeting-identity read unconditionally. |
| `MEETING_NOTES_SCREEN_FRAMES_CONTEXT_ENABLED` | 2026-10-18 | David 2026-10-18, DEC-MTGCTX-001: graduated approved screen-frame context on the notes call. |
| `SCREEN_FRAME_EGRESS_ENABLED` | 2026-10-18 | David 2026-10-18, DEC-MTGCTX-004: graduated the env gate; storage and signer availability remain required. |
| `system_calendar_meeting_context` | 2026-10-18 | David 2026-10-18, DEC-MTGCTX-002: graduated calendar context for all desktop users. |
| `system_calendar_meeting_context_kill` | 2026-10-18 | David 2026-10-18, DEC-MTGCTX-002: calendar-context behavior is now unconditional. |
| `on_device_meeting_identity` | 2026-10-18 | David 2026-10-18, DEC-MTGCTX-003: graduated on-device identity for all desktop users. |
| `on_device_meeting_identity_kill` | 2026-10-18 | David 2026-10-18, DEC-MTGCTX-003: on-device identity behavior is now unconditional. |
| `FREE_TIER_MEMORY_SUPPRESSION` | 2026-10-18 | David 2026-10-18, DEC-FREE-003: remove the memory-formation suppression policy; memory formation remains unconditional. |
| `FREE_TIER_MEMORY_SUPPRESSION_COHORT` | 2026-10-18 | David 2026-10-18, DEC-FREE-003: remove the retired free-tier memory suppression cohort. |
| `KNOWLEDGE_LEDGER_DRAIN_ENABLED` | 2026-10-18 | David 2026-10-18, DEC-FREE-006: remove JIT and the knowledge-ledger drain runtime. |
| `KNOWLEDGE_LEDGER_DRAIN_UID_ALLOWLIST` | 2026-10-18 | David 2026-10-18, DEC-FREE-006: remove JIT and the knowledge-ledger drain runtime. |
| `MEMORY_BELIEF_MODEL_ENABLED` | 2026-10-18 | David 2026-10-18, DEC-MEM-001: remove the belief-model path; production was off and no production output validation existed. |
| `MEMORY_DAILY_MEMORY_SWEEP_COHORT_ENABLED` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `MEMORY_DAILY_MEMORY_SWEEP_COHORT_FLAG` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `MEMORY_DAILY_MEMORY_SWEEP_COHORT_NAME` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `MEMORY_DAILY_MEMORY_SWEEP_COHORT_TIMEOUT_SECONDS` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `MEMORY_DAILY_MEMORY_SWEEP_ENABLED` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `MEMORY_DAILY_MEMORY_SWEEP_KILL_SWITCH` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `MEMORY_DAILY_MEMORY_SWEEP_MAX_MODEL_CANDIDATES` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `MEMORY_DAILY_MEMORY_SWEEP_MAX_MODEL_COST_USD` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `MEMORY_DAILY_MEMORY_SWEEP_MODEL_ENABLED` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `MEMORY_DAILY_MEMORY_SWEEP_MODEL_NAME` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `MEMORY_DAILY_MEMORY_SWEEP_STAGGER_SECONDS` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `MEMORY_DAILY_MEMORY_SWEEP_TIMEZONE_RECONCILIATION_ENABLED` | 2026-10-18 | David 2026-10-18, DEC-MEM-002: remove the daily memory sweep and its runtime controls. |
| `X-Omi-Memory-Belief-Enabled` | 2026-10-18 | David 2026-10-18, DEC-MEM-001: remove the belief-model capability header with its retired execution path. |
| `free-tier-cohort-v1` | 2026-10-18 | David 2026-10-18, DEC-FREE-002: reserved exposure key has no readers. |
| `jit-processing-kill-switch-v1` | 2026-10-18 | David 2026-10-18, DEC-FREE-006: remove JIT admission and its PostHog control. |
| `jit-processing-v1` | 2026-10-18 | David 2026-10-18, DEC-FREE-006: remove JIT admission and its PostHog control. |
| `CONVERSATION_RELEVANCE_JEV_ENABLED` | 2026-10-18 | David 2026-10-18, DEC-JEVREL-003: Jev relevance is governed only by the percentage kill switch. |
| `CONVERSATION_SMART_MERGE_WALLCLOCK_GAP_MODE` | 2026-10-18 | David 2026-10-18: graduate the wall-clock gap rescue; legacy-first behavior is unconditional under smart merge. |
| `EDGE_SHADOW_PERCENT` | 2026-12-01 | The owner ruled retire (kill; delete the code path) on 2026-11-17, due 2026-12-01. listen-edge was never deployed and production listen ran EDGE_SHADOW_PERCENT=0, so no session was ever mirrored. Listen-side mirror deleted. |
| `EDGE_SHADOW_TOKEN` | 2026-12-01 | Config switch that existed only for the listen-side D2 mirror (EDGE_SHADOW_PERCENT, retired the same day); deleted with it. |
| `EDGE_SHADOW_URL` | 2026-12-01 | Config switch that existed only for the listen-side D2 mirror (EDGE_SHADOW_PERCENT, retired the same day); deleted with it. |
| `MEETING_NOTES_EPISODE_SELECTION_EFFORT` | 2026-10-18 | David 2026-10-18: retire model-based episode evidence selection; deterministic selection is unconditional. |
| `clients_from_segments_chunks` | 2026-12-01 | Retired per the 2026-11-17 review (decision kill, terminal off) and the 2026-11-28 ruling: no rule in the flag store or PostHog, so every client read it as off. The phone and macOS apps keep the single from-segments request; the chunked continuation upload is deleted. |
| `AUDIO_ARCHIVE_SYNC_ENABLED` | 2026-12-01 | Stale-flag cleanup 2026-12-01: false on every production service that carried it since 2026-10-14; device sync originals are not archived and sync renditions write the private bucket. Phone batch archival is unchanged. |
| `MEETING_NOTES_EPISODE_SELECTION_TIMEOUT_SECONDS` | 2026-10-18 | David 2026-10-18: retire model-based episode evidence selection; deterministic selection is unconditional. |
| `CONVERSATION_RELEVANCE_JEV_RESCUE` | 2026-10-18 | David 2026-10-18: remove the relevance keep-rescue path. |
| `CONVERSATION_RELEVANCE_JEV_SHADOW_DAILY_CAP` | 2026-10-18 | David 2026-10-18, DEC-JEVREL-001: retire the relevance shadow measurement lane. |
| `CLIENTS_FROM_SEGMENTS_CHUNKS_MODE` | 2026-12-01 | Retired per the 2026-11-17 review (decision kill, terminal off) and the 2026-11-28 ruling: unset on every production workload, so no account was served. from-segments keeps refusing chunked continuation requests with 409; the encrypted chunk staging is deleted. |
| `CLIENTS_FROM_SEGMENTS_CHUNKS_MODE_SERVE_PERCENT` | 2026-12-01 | Retired per the 2026-11-17 review (decision kill, terminal off) and the 2026-11-28 ruling: unset on every production workload, so no account was served. from-segments keeps refusing chunked continuation requests with 409; the encrypted chunk staging is deleted. |
| `CLIENTS_FROM_SEGMENTS_CHUNKS_MODE_SERVE_UID_SHA256S` | 2026-12-01 | Retired per the 2026-11-17 review (decision kill, terminal off) and the 2026-11-28 ruling: unset on every production workload, so no account was served. from-segments keeps refusing chunked continuation requests with 409; the encrypted chunk staging is deleted. |
| `CONVERSATION_RELEVANCE_JEV_SHADOW_PERCENT` | 2026-10-18 | David 2026-10-18, DEC-JEVREL-001: retire the relevance shadow measurement lane. |
| `STT_PAID_SPILLOVER_BUDGET_ENABLED` | 2026-12-01 | Registry decision was pending (one listen canary or retire). The budget was never set in any environment, and with the GPU fleet off no Parakeet capacity refusal can occur, so it could not act. The budget, its Redis admission module, its metric and the three per-provider caps (read only by the budget) are deleted; the cost router itself (STT_ROUTING_*) is unchanged. The serialized session-policy fields stay at their defaults so recorded policies keep their hash. |
| `STT_PAID_SPILLOVER_SONIOX_PER_MINUTE` | 2026-12-01 | Registry decision was pending (one listen canary or retire). The budget was never set in any environment, and with the GPU fleet off no Parakeet capacity refusal can occur, so it could not act. The budget, its Redis admission module, its metric and the three per-provider caps (read only by the budget) are deleted; the cost router itself (STT_ROUTING_*) is unchanged. The serialized session-policy fields stay at their defaults so recorded policies keep their hash. |
| `STT_PAID_SPILLOVER_MODULATE_PER_MINUTE` | 2026-12-01 | Registry decision was pending (one listen canary or retire). The budget was never set in any environment, and with the GPU fleet off no Parakeet capacity refusal can occur, so it could not act. The budget, its Redis admission module, its metric and the three per-provider caps (read only by the budget) are deleted; the cost router itself (STT_ROUTING_*) is unchanged. The serialized session-policy fields stay at their defaults so recorded policies keep their hash. |
| `STT_PAID_SPILLOVER_DEEPGRAM_PER_MINUTE` | 2026-12-01 | Registry decision was pending (one listen canary or retire). The budget was never set in any environment, and with the GPU fleet off no Parakeet capacity refusal can occur, so it could not act. The budget, its Redis admission module, its metric and the three per-provider caps (read only by the budget) are deleted; the cost router itself (STT_ROUTING_*) is unchanged. The serialized session-policy fields stay at their defaults so recorded policies keep their hash. |
| `CONVERSATION_RELEVANCE_JEV_UID_ALLOWLIST` | 2026-10-18 | David 2026-10-18, DEC-JEVREL-003: remove dev-only UID selection; percentage is the sole relevance cohort control. |
| `CONVERSATION_RELEVANCE_KEEP_ALL_PERCENT` | 2026-10-18 | David 2026-10-18, DEC-JEVREL-002: remove the keep-all comparison arm; the live value was zero everywhere. |
| `CONVERSATION_SMART_MERGE_UID_ALLOWLIST` | 2026-10-18 | David 2026-10-18: smart merge is universal; the allowlist was empty everywhere. |
| `DESKTOP_PENDANT_CALL_LINK_MODE` | 2026-10-18 | David 2026-10-18: kill desktop and pendant call linking; existing capture groups remain untouched. |
| `DESKTOP_PENDANT_CALL_LINK_PERCENT` | 2026-10-18 | David 2026-10-18: kill desktop and pendant call linking; existing capture groups remain untouched. |
| `STT_PRERECORDED_LANGUAGE_GATE_PERCENT` | 2026-12-01 | Registry decision was pending (ramp 5, 25, 100 percent). It was never set in any environment, so every account kept the Modulate probe path, and with the GPU fleet off the self gate has no default endpoint. The percent reader, the uid or audio-hash cohort, the enforced branch and its metric are deleted; the shadow gate, the confident skip on legacy sync and the vendor-outage self-LID fallback stay. |
| `MEETING_NOTES_EPISODE_JEV_THRESHOLD` | 2026-10-18 | David 2026-10-18: remove the retired Jev episode evidence selector threshold. |
| `MEETING_NOTES_EPISODE_SELECTION` | 2026-10-18 | David 2026-10-18: remove the Jev and Luna evidence selector; deterministic selection remains unconditional. |
| `MEMORY_OWNER_JEV_FLIP_ENABLED` | 2026-10-18 | David 2026-10-18: owner labels did not reach the bar; owner attribution is being fixed at the source. |
| `MEMORY_OWNER_JEV_FLIP_PERCENT` | 2026-10-18 | David 2026-10-18: owner labels did not reach the bar; owner attribution is being fixed at the source. |
| `MEMORY_OWNER_JEV_SHADOW_DAILY_CAP` | 2026-10-18 | David 2026-10-18: owner labels did not reach the bar; owner attribution is being fixed at the source. |
| `MEMORY_OWNER_JEV_SHADOW_PERCENT` | 2026-10-18 | David 2026-10-18: owner labels did not reach the bar; owner attribution is being fixed at the source. |
| `CAPTURE_JEV_SHADOW_ENABLED` | 2026-10-17 | EXP-003 concluded no-go 2026-10-17; replaced by deterministic shared-speech matcher |
| `CAPTURE_JEV_SHADOW_EXPIRY` | 2026-10-17 | EXP-003 concluded no-go 2026-10-17; replaced by deterministic shared-speech matcher |
| `CAPTURE_JEV_SHADOW_GLOBAL_DAILY_CAP` | 2026-10-17 | EXP-003 concluded no-go 2026-10-17; replaced by deterministic shared-speech matcher |
| `CAPTURE_JEV_SHADOW_PERCENT` | 2026-10-17 | EXP-003 concluded no-go 2026-10-17; replaced by deterministic shared-speech matcher |
| `CAPTURE_JEV_SHADOW_UID_ALLOWLIST` | 2026-10-17 | EXP-003 concluded no-go 2026-10-17; replaced by deterministic shared-speech matcher |
| `CAPTURE_JEV_SHADOW_USER_DAILY_CAP` | 2026-10-17 | EXP-003 concluded no-go 2026-10-17; replaced by deterministic shared-speech matcher |
| `DREAM_AGENT_GLOBAL_DAILY_USD` | 2026-10-15 | Reservation headroom replaced the $15000 global ceiling and its 64 spend shards. Per-user daily_usd remains. |
| `MEETING_NOTES_EPISODE_EVIDENCE_ENABLED` | 2026-10-08 | Removed unconsumed episode evidence capture after legacy notes writer deletion |
| `autoCreateSpeakersEnabled` | 2026-09-26 | Shipped developer preference removed; create_speakers always true |
| `context_buckets` | 2026-09-24 | Unused nominal enable row; bundle identity owns the active gate |
| `DREAM_REQUIRED_INTAKE_BACKLOG_COHORT` | 2026-12-01 | Retired with DREAM_REQUIRED_INTAKE_BACKLOG_ENABLED; the empty cohort admitted nobody. |
| `DREAM_REQUIRED_INTAKE_BACKLOG_ENABLED` | 2026-12-01 | Never enabled in production (decision pending, planned on). Removed Dream's retrospective fold-in of pre-cutoff required submissions and the Dream-only resolve_required_memory edit; those submissions stay pending and ordinary required intake is unchanged. |
| `daily-memory-sweep-v1` | 2026-09-24 | Decoy name never authorizes JIT or sweep admission |
| `desktop-onboarding-rerun` | 2026-09-26 | Onboarding rerun policy removed; onboarding resumes via persisted state |
| `desktop_persistent_capture_stream` | 2026-09-26 | Persistent capture stream removed; capture uses the one-shot path |
| `isWorkstreamPoolingEnabled` | 2026-09-26 | Workstream pooling gate and its delivery path removed |
| `mobile-experiments-enabled` | 2026-09-26 | Empty mobile experiment framework removed |
| `jit-processing-ledger-migration-v1` | 2026-09-24 | Old ledger migration name never authorizes JIT processing |
| `mobile-summary-feedback-layout-v1` | 2026-09-26 | Experiment removed; summary feedback uses the standard layout |
| `MEETING_NOTES_RICH_CONTEXT_ENABLED` | 2026-10-08 | Graduated on behavior |
| `MEETING_NOTES_SCREEN_TEXT_CONTEXT_ENABLED` | 2026-10-08 | Graduated on behavior |
| `MEETING_RECEIPT_RECONCILER_ENABLED` | 2026-10-08 | Never-run code removed |
| `MEMORY_CANONICAL_GRAPH_BACKFILL_ENABLED` | 2026-10-08 | Never-run code removed |
| `COMMITMENT_FOLLOWUP_TASKS_QUEUE` | 2026-10-26 | Commitment follow-up producer deleted |
| `COMMITMENT_FOLLOWUP_TASKS_HANDLER_URL` | 2026-10-26 | Commitment follow-up producer deleted |
| `COMMITMENT_FOLLOWUP_TASKS_INVOKER_SA` | 2026-10-26 | Commitment follow-up producer deleted |
| `MENTOR_GATE_DEBOUNCE_ENABLED` | 2026-10-08 | Graduated on behavior |
| `MENTOR_GATE_PROMPT_CACHE_ENABLED` | 2026-10-08 | Graduated on behavior |
| `OMI_LLM_GPT56_EXPLICIT_CACHE_ENABLED` | 2026-10-08 | Graduated on behavior |
| `STT_CONNECT_ORDER_FROM_CONFIG` | 2026-10-08 | Graduated on behavior |
| `TRANSCRIPT_CHUNK_INDEXING_ENABLED` | 2026-10-08 | Never-run code removed |
| `EPISODES_UID_ALLOWLIST` | 2026-11-09 | David 2026-11-09 graduation: redundant cohort allowlist removed with the permanent 100 percent admission. |
| `EPISODES_PERCENT` | 2026-11-09 | David 2026-11-09 flag rulings: graduate to recorded production behavior (full); control removed. |
| `CONVERSATION_REPROCESS_RESULT_CONTRACT_ENABLED` | 2026-11-09 | David 2026-11-09 flag rulings: graduate to recorded production behavior (off); control removed. |
| `FIRST_SUMMARY_DEADLINE_PERCENT` | 2026-11-09 | David 2026-11-09 flag rulings: graduate to recorded production behavior (full); control removed. |
| `SPEAKER_MATCH_SCORES_ENABLED` | 2026-11-09 | David 2026-11-09 flag rulings: graduate to recorded production behavior (full); control removed. |
| `CONVERSATION_NOTES_AGENT_PERCENT` | 2026-11-09 | David 2026-11-09 flag rulings: graduate to recorded production behavior (full); control removed. |
| `AUDIO_ARCHIVE_COALESCE_ENABLED` | 2026-11-09 | David 2026-11-09 flag rulings: graduate to recorded production behavior (full); control removed. |
| `FIRST_SUMMARY_DEADLINE_ENABLED` | 2026-11-09 | David 2026-11-09 flag rulings: graduate to recorded production behavior (full); control removed. |
| `SERVER_BATCH_ONLY_VISIBLE_RESTORE_PERCENT` | 2026-11-09 | David 2026-11-09 flag rulings: graduate to recorded production behavior (off); control removed. |
| `BATCH_HELD_POLL_SKIP_ENABLED` | 2026-11-21 | SCA-3503. Held-poll terminal filtering was disabled on 2026-11-18 and the required evidence was never produced. |
| `BATCH_PROJECTION_FINISH_BACKOFF_ENABLED` | 2026-11-21 | SCA-3503. The production window showed no read savings and hit the 5xx rollback trigger. |
| `SONIOX_IDLE_COHORT_PERCENT` | 2026-11-21 | SCA-3503. The listen cohort was pinned at zero when retirement was approved. |
| `SONIOX_IDLE_COHORT_CLOSE_SECONDS` | 2026-11-21 | SCA-3503. The listen cohort was pinned at zero when retirement was approved. |
| `SONIOX_IDLE_COHORT_REARM_SECONDS` | 2026-11-21 | SCA-3503. The listen cohort was pinned at zero when retirement was approved. |
| `SONIOX_IDLE_COHORT_MAX_CLOSES_PER_HOUR` | 2026-11-21 | SCA-3503. The listen cohort was pinned at zero when retirement was approved. |
| `LIVE_CAPTURE_WINDOW_MERGE_PRESERVATION` | 2026-11-22 | Provider-piece preservation retired at its serving value of false. Independent accepted-send window union remains available. |
| `BATCH_PIPELINE_SHARED_LIVE_ENABLED` | 2026-11-21 | David 2026-11-21 (survey item 19): retire; off in overlay and live everywhere, no M3 readout by 11-20. Shared-live GPU pull, its capacity snapshot, GPU reservation and worker pool kind removed. |
| `EPISODE_LIVE_MEMBER_CLOSE_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_EMPTY_MEMBER_CLEANUP_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_COMPOSE_ANCHORED_WAIT_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_COMPOSE_SETTLED_TERMINAL_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_COMPOSER_CONTEXT_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_COMPOSER_DETAIL_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_COMPOSE_TRANSCRIPT_WAIT_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_COMPOSE_TRANSCRIPT_READY_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `HOME_LIVE_OWNER_CACHE_ENABLED` | 2026-11-29 | SCA-5535 PR4a deleted its only reader with the unreachable Episodes modules. |
| `HOME_LIVE_MEMBER_NOTES_BOUNDED_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `HOME_LIVE_MEMBER_NOTES_DEFERRED_ENABLED` | 2026-11-29 | SCA-5535 PR4a deleted its only reader with the unreachable Episodes modules. |
| `EPISODE_F_JOIN_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_F_JOIN_PERCENT` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `episode_f_join` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_COMPOSE_SETTLE_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_COMPOSE_LATE_ATTACH_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_COMPOSER_THRIFT` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_ATTACH_OPTIMIZATIONS_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_ATTACH_CONTENT_GATE_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_ATTACH_NOOP_SCHEDULE_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_ATTACH_OWNER_REUSE_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_ATTACH_MEMBERSHIP_DEDUPE_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_ATTACH_ROW_VISIBILITY_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_ATTACH_WALK_CONTEXT_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_ATTACH_DUPLICATES_DEDUPE_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_RECORDED_TIME_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_BATCH_CLOSE_ATTACH_ENABLED` | 2026-11-29 | SCA-5535 PR4a deleted its only reader with the unreachable Episodes modules. |
| `EPISODE_BATCH_ADMISSION_ATTACH_ENABLED` | 2026-11-29 | SCA-5535 PR4a deleted its only reader with the unreachable Episodes modules. |
| `EPISODE_LIVE_TIMER_START_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODES_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODES_CLIENT_CHANNELS` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_HARD_CAP_ACROSS_CONVERSATIONS` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_CARRY_ON_SESSION_END` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `HOME_HIDE_EPISODE_MEMBERS` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_MOMENT_OUTPUT_VALIDATOR` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `EPISODE_COMPOSER` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `OCCASION_CONVERSATIONS_ENABLED` | 2026-11-29 | SCA-5535 PR4b deleted the Episodes engine; nothing reads it (ruling: David 2026-11-29, delete Episodes, recorded on anx card:m-legacy). |
| `MEETING_NOTES_EPISODE_EFFORT` | 2026-11-29 | SCA-5535 PR4a deleted its only reader with the unreachable Episodes modules. |
| `MEETING_NOTES_EPISODE_THINKING_MAX_INPUT_BYTES` | 2026-11-29 | SCA-5535 PR4a deleted its only reader with the unreachable Episodes modules. |
| `DREAM_STATE_PASS_MODE` | 2026-11-16 | SCA-5315: a96ada8922c deleted the Dream state pass and its only reader on 2026-11-16. The shadow value stayed on backend-sync and backend-sync-backfill; this row lets the deployer drop it. |
| `PARAKEET_JA_WINDOW_PERCENT` | 2026-11-30 | Decision kill (owner two-lane lead, 2026-11-30): live Parakeet fleet retired (0 replicas), no ja deployment; Japanese stays on vendors. The ja window code, its config module and the parakeet chart ja block are deleted. |
| `HOSTED_PARAKEET_JA_API_URL` | 2026-11-30 | Decision kill (owner two-lane lead, 2026-11-30): live Parakeet fleet retired (0 replicas), no ja deployment; Japanese stays on vendors. The ja window code, its config module and the parakeet chart ja block are deleted. |
| `AUDIO_ARCHIVE_STOP_PCM_ENABLED` | 2026-11-30 | Decision kill (owner two-lane lead, 2026-11-30): superseded by the durable audio outbox and lossless PCM compaction (c6f8c99c767); custody unchanged. The STOP_PCM phase, its PCM-write skip and the pcm_writes_avoided counter are deleted. |
| `AUDIO_ARCHIVE_STOP_PCM_PERCENT` | 2026-11-30 | Decision kill (owner two-lane lead, 2026-11-30): superseded by the durable audio outbox and lossless PCM compaction (c6f8c99c767); custody unchanged. The STOP_PCM phase, its PCM-write skip and the pcm_writes_avoided counter are deleted. |
| `clients_refactor` | 2026-11-30 | Retired per the existing kill decision; the absent/default shadow behavior is fixed to legacy/off. |
| `MOBILE_BATCH_UPLOAD_HOLD_IOS_MIN_BUILD` | 2026-12-08 | 小蜗 fork 里没有读取方；它的读取方属于已删除的 Python 后端（REBRAND-TODO 2026-11）。 |
| `ANDROID_BILLING` | 2026-12-08 | 只被已删除的 Python 后端读取（REBRAND-TODO 2026-11）。 |
| `ANDROID_PLAY_BILLING_COHORT` | 2026-12-08 | 只被已删除的 Python 后端读取（REBRAND-TODO 2026-11）。 |
| `ANDROID_PLAY_BILLING_MIN_BUILD` | 2026-12-08 | 只被已删除的 Python 后端读取（REBRAND-TODO 2026-11）。 |
| `PREPAID_CODE_REDEEM` | 2026-12-08 | 只被已删除的 Python 后端读取（REBRAND-TODO 2026-11）。 |
| `STOREFRONT_LOCAL_CURRENCY` | 2026-12-08 | 只被已删除的 Python 后端读取（REBRAND-TODO 2026-11）。 |
| `STOREFRONT_LOCAL_CURRENCY_TABLE` | 2026-12-08 | 只被已删除的 Python 后端读取（REBRAND-TODO 2026-11）。 |
| `maintenance_notice` | 2026-12-08 | 只被已删除的 Python 后端读取（REBRAND-TODO 2026-11）。 |
