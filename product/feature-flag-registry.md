<!-- feature-flag-registry as-of: 2026-11-29 -->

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
| `onboarding-variant` | on | uicleanup | [product/experiments/onboarding-variant.md](../../product/experiments/onboarding-variant.md) | 2026-11-13 OVERDUE |
| `paywall-variant` | on | uicleanup | [product/experiments/paywall-variant.md](../../product/experiments/paywall-variant.md) | 2026-11-12 OVERDUE |

## Overdue for a decision

These rollout/experiment entries passed their effective review due date.
The checker warns during the seven-day grace, then fails. Ramp, retire,
or use the row's one bounded extension; decided rows must retire the code path.

- `client_telemetry_transport_shadow` — review_by 2026-11-12; effective due 2026-11-22 (uicleanup)
- `clients_boundary_evidence` — review_by 2026-11-07; effective due 2026-11-22 (uicleanup)
- `clients_from_segments_chunks` — review_by 2026-11-07; effective due 2026-11-22 (lead2)
- `clients_refactor` — review_by 2026-11-07; effective due 2026-11-22 (auditfix)
- `custody_capture_committed_release` — review_by 2026-11-07; effective due 2026-11-22 (lead2)
- `desktop-contextual-upsells` — review_by 2026-11-13; effective due 2026-11-22 (uicleanup)
- `desktop-plan-storefront` — review_by 2026-11-13; effective due 2026-11-22 (uicleanup)
- `mobile-chat-apps` — review_by 2026-11-09; effective due 2026-11-22 (uicleanup)
- `mobile-contextual-upsells` — review_by 2026-11-12; effective due 2026-11-22 (uicleanup)
- `mobile-on-device-overflow` — review_by 2026-11-13; effective due 2026-11-22 (auditfix)
- `mobile-plan-storefront` — review_by 2026-11-12; effective due 2026-11-22 (subscription lead)
- `mobile-session-replay` — review_by 2026-11-25 (nik)
- `onboarding-setup-rating-prompt` — review_by 2026-11-05; effective due 2026-11-22 (uicleanup)
- `onboarding-variant` — review_by 2026-11-13; effective due 2026-11-22 (uicleanup)
- `paywall-variant` — review_by 2026-11-12; effective due 2026-11-22 (uicleanup)
- `screen_activity_lossless_sync` — review_by 2026-11-06; effective due 2026-11-22 (uicleanup)
- `summary-generation-v2` — review_by 2026-11-16; effective due 2026-11-22 (uicleanup)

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
| `onboarding-variant` | Mobile first-run onboarding A/B/C/D after sign-in and consent: control (native steps unchanged) / reid (device-first onboarding rendered from a web page, OTA; payload names it) / yinka (onboarding ending in a first conversation, PR #21445, native) / pocket (Pocket's order and trial mechanics, native). Client-evaluated multivariate flag; an unread flag, an unknown variant or a reid payload without an https URL is control; the page never owns completion | mobile | posthog | closed | — | — | — | expected (exposure) | graduate | on | 2026-11-13 | uicleanup |
| `paywall-variant` | Mobile paywall A/B test: control (current PlansSheet) / outline (PR #21412 soft paywall, native) / web (webview paywall whose page is the variant) / trial (native free-trial paywall shown once right after sign-up, Stripe checkout with trial_days). Client-evaluated multivariate flag; control collapses to the shipped sheet, paid readers and App Review builds never see a variant | mobile | posthog | closed | — | — | — | expected (exposure) | graduate | on | 2026-11-12 | uicleanup |

### rollout

| key | summary | surfaces | kind | fail | _base | dev | prod | PostHog row | decision | terminal | review_by | owner |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `client_telemetry_transport_shadow` | Default-off shadow transport mirroring client reliability telemetry to the frozen backend collector; PostHog stays the source of record until parity | macos | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-11-12 | uicleanup |
| `clients_boundary_evidence` | Opt-in additive desktop meeting BoundarySignals; local segmentation remains authoritative | macos | posthog | closed | — | — | — | expected (enable) | kill | off | 2026-11-07 | uicleanup |
| `clients_from_segments_chunks` | Opt-in continuation uploads preserving segments and one session id; requires the server continuation cohort | mobile, macos | posthog | closed | — | — | — | expected (enable) | kill | off | 2026-11-07 | lead2 |
| `clients_refactor` | PostHog serving cohort for finished Home episode rows, explicit owner labels and id-only desktop label merges; absent is shadow | mobile, macos | posthog | closed | — | — | — | expected (enable) | kill | off | 2026-11-07 | auditfix |
| `custody_capture_committed_release` | Data-release opt-in; only explicit boolean true replaces transcript coverage with exact capture_committed proof | mobile | posthog | closed | — | — | — | expected (enable) | kill | off | 2026-11-07 | lead2 |
| `desktop-contextual-upsells` | macOS 80% budget nudge and exhausted-budget entry to the plans sheet (trigger=usage_budget); default off; requires desktop-plan-storefront | macos | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-11-13 | uicleanup |
| `desktop-plan-storefront` | macOS backend-driven ladder-v1 plans section in Settings > Plan & Usage; default off; existing checkout and upgrade rails unchanged | macos | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-11-13 | uicleanup |
| `mobile-chat-apps` | Mobile Chat apps entry on Integrations (connect Telegram/iMessage); client-evaluated, default off. The payload carries each channel's provider id and address (Telegram bot username, iMessage number); the backend per-channel policy and paid-plan entitlement remain the authority; prod Telegram is all-paid and iMessage stays David-only | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-11-09 | uicleanup |
| `mobile-contextual-upsells` | Mobile 80% budget banner and backend-decided Pro gate entry; default off; legacy access unchanged; requires mobile-plan-storefront | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-11-12 | uicleanup |
| `mobile-on-device-overflow` | Mobile on-device transcription after live hours run out: at-cap choice sheet, model setup, schedule, conversations queue banner, provenance and settings; default off; existing at-cap plans flow unchanged | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-11-13 | auditfix |
| `mobile-plan-storefront` | Mobile backend-driven plans sheet; default off; existing payment rails and App Review hiding unchanged | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-11-12 | subscription lead |
| `mobile-session-replay` | Mobile PostHog session replay, unmasked (frames show the screen as the user sees it); Omi-store boolean in new clients, proposed 5% plus internal UID list, default off. Never records with product analytics off, in App Review (subscription UI hidden; sandbox-receipt installs wait for that answer) or in the background | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-11-25 | nik |
| `onboarding-setup-rating-prompt` | Mobile onboarding Setting up your Omi page with the store-rating pre-prompt before the completion screen; client-evaluated, default off so the flow is unchanged and store review never sees it | mobile | posthog | closed | — | — | — | expected (enable) | kill | off | 2026-11-05 | uicleanup |
| `screen_activity_lossless_sync` | Enable lossless screen sync on stable | macos | posthog | closed | — | — | — | absent (enable) | graduate | on | 2026-11-06 | uicleanup |
| `summary-generation-v2` | Mobile conversation-detail summary redesign: Not summarized yet card, Summarize with template sheet, summary source chips and inline failure cards; client-evaluated, default off; reliability fixes and the single in-tab progress state ship without it | mobile | posthog | closed | — | — | — | absent (enable) | pending | undecided | 2026-11-16 | uicleanup |

### ops_kill

| key | summary | surfaces | kind | fail | _base | dev | prod | PostHog row | decision | terminal | review_by | owner |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `client_telemetry_posthog_retirement` | Kill switch that stops moved infrastructure telemetry on PostHog after parity; desktop_health_event and connection-balance events are structurally exempt | macos | posthog | inverted | — | — | — | absent (enable) | keep | keep | — | auditfix |
| `desktop-rating-prompt-disabled` | Stop the rating prompt | macos | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | unowned |
| `free-tier-kill-switch-v1` | Remote free-tier stop | macos | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | unowned |
| `mobile-free-tier-on-device-stt-disabled` | Stop live on-device transcription once a plan's cloud minutes are spent (S17 SttModeResolver); false or absent keeps it on, so at-cap users transcribe on the phone instead of the held Omi socket | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | free-tier-on-device |
| `mobile-local-preview-disabled` | Stop the iOS and Android clients declaring local_preview=enabled on /v4/listen; false or absent keeps the on-device live preview request on for batch-lane sessions | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | auditfix |
| `mobile-speech-analyzer-disabled` | Force existing iOS freemium fallback to SFSpeech; false or absent selects SpeechAnalyzer on supported iOS 26 devices/locales | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | auditfix |
| `mobile-wal-delta-index-off` | True makes the iOS and Android clients save the WAL recording index through the pre-delta full-snapshot writer; false or absent keeps the delta index worker on | mobile | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | auditfix |
| `negative_feedback_remediation_kill` | Stop negative-feedback remediation on macOS | macos | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | unowned |
| `screen_activity_lossless_sync_kill` | Beta lossless screen sync stop | macos | posthog | inverted | — | — | — | expected (kill) | keep | keep | — | auditfix |
| `screen_task_jev_gate` | Default-on screen OCR text dedupe gate using Jev; explicit false is the kill switch; flag read failures keep it on | macos | posthog | open | — | — | — | expected (enable) | keep | keep | — | auditfix |

### config_switch

| key | summary | surfaces | kind | fail | _base | dev | prod | PostHog row | decision | terminal | review_by | owner |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| `VITE_ENABLE_GMAIL_SESSION` | Keep shipped Gmail session integration enabled | windows | build_define | open | — | — | — | — | keep | keep | — | unowned |
| `X-Omi-Memory-Default-Delete-Supported` | Indicate default-memory deletion support | backend, macos | server_capability | closed | — | — | — | — | keep | keep | — | unowned |
| `X-Omi-Memory-Device-Scope-Supported` | Indicate device-scoped memory query support | backend, macos, windows | server_capability | closed | — | — | — | — | keep | keep | — | unowned |
| `mobile-chat-apps-all-channels` | Omi store only: private chat channel endpoints for David; prevents the public Telegram rule from exposing iMessage/WhatsApp. Default off, explicit allowlist only; backend channel admission remains authoritative | mobile | posthog | closed | — | — | — | absent (enable) | keep | keep | — | auditfix |
| `orphan_audio_reclaim_off` | Only resolved false permits foreground aged orphan reclaim; true, unknown or unreadable retains all files | mobile | posthog | closed | — | — | — | expected (kill) | keep | keep | — | mobile-custody |
| `orphan_audio_recovery_off` | True stops non-destructive foreground orphan audio adoption; unknown or false keeps recovery on | mobile | posthog | open | — | — | — | expected (kill) | keep | keep | — | mobile-custody |
| `upload_end_marker_off` | True stops the phone sending the end-of-recording marker; absent, false or unreadable sends it | mobile | posthog | open | — | — | — | absent (kill) | keep | keep | — | lifecycle-owner |
| `watch_copy_dedupe_off` | True keeps and uploads Watch recovery copies; false deduplicates copies covered at least 95% by server-reachable live custody | mobile | posthog | closed | — | — | — | expected (kill) | keep | keep | — | uicleanup |

## Rollout ramp plans

| key | cohorts | clean metric | expander | done_by |
| --- | --- | --- | --- | --- |
| `clients_boundary_evidence` | integrated synthetic and test cohort → 1% → 10% → 100% | Zero custody loss, duplicate session/chunk conversations, manual-label regressions, false frame acceptance or new upload failures; omi_clients_refactor_shadow_total errors stay zero | dazheng | 2026-10-26 |
| `clients_from_segments_chunks` | integrated synthetic and test cohort → 1% → 10% → 100% | Zero custody loss, duplicate session/chunk conversations, manual-label regressions, false frame acceptance or new upload failures; omi_clients_refactor_shadow_total errors stay zero | dazheng | 2026-10-26 |
| `clients_refactor` | integrated synthetic and test cohort → 1% → 10% → 100% | Zero custody loss, duplicate session/chunk conversations, manual-label regressions, false frame acceptance or new upload failures; omi_clients_refactor_shadow_total errors stay zero | dazheng | 2026-10-26 |
| `custody_capture_committed_release` | integrated synthetic and test cohort → 1% → 10% → 100% | Zero custody loss, duplicate session/chunk conversations, manual-label regressions, false frame acceptance or new upload failures; omi_clients_refactor_shadow_total errors stay zero | dazheng | 2026-10-26 |
| `mobile-session-replay` | internal test identities → 20% of new device owners during onboarding → 50% of new device owners | Stored frames match the device screen in sampled recordings; no rise in slow frames (lag recorder) or crash-free rate in the cohort; recording volume within the PostHog replay budget | nik | 2026-11-25 |
| `orphan_audio_reclaim_off` | David device → whole fleet within one week | Census unreferenced count falls by exactly deleted count; missing-recording reports do not rise | mobile custody lead | 2026-11-24 |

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
| `MEETING_NOTES_EPISODE_SELECTION_EFFORT` | 2026-10-18 | David 2026-10-18: retire model-based episode evidence selection; deterministic selection is unconditional. |
| `MEETING_NOTES_EPISODE_SELECTION_TIMEOUT_SECONDS` | 2026-10-18 | David 2026-10-18: retire model-based episode evidence selection; deterministic selection is unconditional. |
| `CONVERSATION_RELEVANCE_JEV_RESCUE` | 2026-10-18 | David 2026-10-18: remove the relevance keep-rescue path. |
| `CONVERSATION_RELEVANCE_JEV_SHADOW_DAILY_CAP` | 2026-10-18 | David 2026-10-18, DEC-JEVREL-001: retire the relevance shadow measurement lane. |
| `CONVERSATION_RELEVANCE_JEV_SHADOW_PERCENT` | 2026-10-18 | David 2026-10-18, DEC-JEVREL-001: retire the relevance shadow measurement lane. |
| `CONVERSATION_RELEVANCE_JEV_UID_ALLOWLIST` | 2026-10-18 | David 2026-10-18, DEC-JEVREL-003: remove dev-only UID selection; percentage is the sole relevance cohort control. |
| `CONVERSATION_RELEVANCE_KEEP_ALL_PERCENT` | 2026-10-18 | David 2026-10-18, DEC-JEVREL-002: remove the keep-all comparison arm; the live value was zero everywhere. |
| `CONVERSATION_SMART_MERGE_UID_ALLOWLIST` | 2026-10-18 | David 2026-10-18: smart merge is universal; the allowlist was empty everywhere. |
| `DESKTOP_PENDANT_CALL_LINK_MODE` | 2026-10-18 | David 2026-10-18: kill desktop and pendant call linking; existing capture groups remain untouched. |
| `DESKTOP_PENDANT_CALL_LINK_PERCENT` | 2026-10-18 | David 2026-10-18: kill desktop and pendant call linking; existing capture groups remain untouched. |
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
