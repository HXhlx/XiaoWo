# App (Flutter)

UI: [contract](docs/ux-contract.md).

Speakers: `SpeakerNames`/`DiarizationLabel` (`lib/ui/format/`); `EpisodePresentation.participants` counts names.

## Build Bootstrap

### Flavors
- **dev**: Android `com.friend.ios.dev`, iOS `com.friend-app-with-wearable.ios12.development` — uses `.dev.env`
- **prod**: Android `com.friend.ios`, iOS `com.friend-app-with-wearable.ios12` — uses `.env`
- **raybanDat**: camera-capable iOS target with the same iOS development identity; `scripts/rayban_dat.sh` excludes mcumgr only for that transaction, then restores the default graph.

### Version string
`pubspec.yaml` (`1.0.543+992`) is the local placeholder. Store binaries ignore it: Codemagic sets `BUILD_NAME` from the latest store version and `BUILD_NUMBER` to max(store)+1 (pubspec seeds only with no store history). Analytics/Crashlytics `build_number` is `OMI_BUILD_NUMBER`. Authoritative: stores = Codemagic; local/dev = pubspec; analytics = `OMI_BUILD_NUMBER`.

### Release
Train 14:00 UTC (upstream's GREEN gate fires at 13:15 UTC) → iOS phased 100% after 12h; Android 1%→10%→50%→100%; rollout-advance every 4h on a ≤26h GREEN receipt, all on the default branch (`xiaowo-main`). **Never withdraw an iOS version Apple has to ship a newer one.** `.github/agent-docs/mobile-release-process.md`.

### Generated Files (never edit)
envied, json_serializable, and flutter_gen: `flutter pub run build_runner build`. Pigeon (`lib/pigeon_interfaces.dart` → `lib/gen/` + iOS/Android stubs): `dart run pigeon --input lib/pigeon_interfaces.dart` — pigeon 26 no longer ships a build_runner builder, so build_runner alone leaves the stubs stale. ARB → `flutter gen-l10n` (`lib/l10n/app_localizations*.dart`). Never edit `*.g.dart` / `*.gen.dart`.

### Setup Sequence
```bash
bash setup.sh ios    # or: bash setup.sh android
```
This handles: pub get, build_runner, gen-l10n, and flavor configuration.

For physical-device builds, use the wrapper: it owns `dev + local_dev` and `prod + mobile_beta` pairing plus auth env setup. Direct builds must first run
`scripts/validate_mobile_build_config.sh --flavor <dev|prod> --profile <profile>`
with the matching `OMI_APP_PROFILE`; release/profile helpers do this too.
`OMI_MOBILE_BUILD_MODE=profile` installs an AOT build that opens untethered
(debug builds need `flutter run` attached on a physical iPhone; see README).

## Native Bridge

### Pigeon Interface (bidirectional, iOS ↔ Dart)
- Contract: `lib/pigeon_interfaces.dart` — paired host/Flutter APIs for the watch recorder, BLE, and Ray-Ban Meta
- Dart side: `lib/gen/pigeon_communicator.g.dart`
- iOS side: `ios/Runner/PigeonCommunicator.g.swift`
- Android side: `android/app/src/main/kotlin/com/friend/ios/PigeonCommunicator.g.kt`
- Implementation: `ios/Runner/RecorderHostApiImpl.swift`
- After editing the contract, regenerate: `dart run pigeon --input lib/pigeon_interfaces.dart`

### MethodChannel (Phone Calls)
- Channel: `com.omi/phone_calls` + EventChannel `com.omi/phone_calls/events`
- Dart: `lib/services/phone_call_service.dart`
- iOS: `ios/Runner/PhoneCalls/OmiPhoneCallsPlugin.swift`
- Android: `android/app/src/main/kotlin/com/friend/ios/phonecalls/PhoneCallsPlugin.kt`
- Methods: initialize, makeCall, endCall, toggleMute, toggleSpeaker

On-device speech deadlines and cleanup: [contract](../.github/agent-docs/on-device-speech.md).

### MethodChannel (Phone accessibility & system ASR)
- `com.omi/accessibility` + EventChannel `com.omi/accessibility/events` (Android screen reading): Dart `lib/services/accessibility/accessibility_reader_service.dart`, Kotlin `android/app/src/main/kotlin/com/friend/ios/a11y/`; methods: isServiceEnabled, snapshotScreen, openAccessibilitySettings, tapNode, setNodeText, globalAction
- `com.omi/system_asr` (one-shot system recognizer, `local-asr-system` card): Dart `lib/local_backend/system_asr_surface.dart`, Kotlin `SystemAsrPlugin.kt` in the same Kotlin dir; method: recognize

### MethodChannel (On-device tool surface)
- `com.omi.device_tools` (`lib/services/device_tools/device_tool_surface.dart`, iOS `DeviceToolsService.swift`): `search_contacts`, `propose_message`, `request_permission`. iOS verb is **propose** — the compose sheet is the approval; cancelled ≠ delivered. Rides `device_tools` on `POST /v2/messages` + `tool:` SSE frames, never surfaced to chat UI. Contract: `desktop/macos/docs/device-tool-surface.md`.

## Permission Matrix

| Permission | Android | iOS | Feature |
|-----------|---------|-----|---------|
| Microphone | RECORD_AUDIO | NSMicrophoneUsageDescription | Recording, speech profile |
| Bluetooth | BLUETOOTH_SCAN, BLUETOOTH_CONNECT | NSBluetoothAlwaysUsageDescription | 小蜗 device connection |
| Location | ACCESS_FINE_LOCATION | NSLocationUsageDescription | Background features |
| Contacts | READ_CONTACTS | NSContactsUsageDescription | People recognition |
| Calendar | READ/WRITE_CALENDAR | NSCalendarsUsageDescription | Calendar integration |
| Camera | — | NSCameraUsageDescription | QR/photo features |
| Notifications | POST_NOTIFICATIONS | (automatic) | Push notifications |
| Background | FOREGROUND_SERVICE_* (5 types) | UIBackgroundModes (7 modes) | Continuous capture |

## Test Strategy

### Test Structure
- `test/spine/` — protected contracts (see `contracts/spine/` and `scripts/check_spine_contracts.py`); `test/unit/` — auth and utilities
- `test/widgets/` — UI components (shimmer, waveform, transcript)
- `test/providers/` — State management (capture_provider, device_provider)
- `test/utils/` — Utility functions (localization helpers)

### Running Tests
```bash
bash test.sh            # all unit/widget tests (hermetic)
flutter test test/unit/ # specific directory
(cd android && ./gradlew :app:testDevDebugUnitTest)     # Android JVM: JDK 21, SDK 36
```

`test.sh` bootstraps missing inputs with empty `API_BASE_URL`. The suite is the CI journey lane (`journeys-hermetic` in `mobile-app-checks.yml`).

Native: `ruby ios/test/batch_audio_energy_test.rb`.

### Performance
UI: `bash app/tool/perf_gate.sh` ([guide](integration_test/perf/README.md)); red blocks shipping.
Heavy: `bash app/tool/perf_device_run.sh` ([never-uninstall guide](tool/perf/README.md)).

### Test Patterns
- Mock singletons (SharedPreferencesUtil, AuthService) since they aren't injectable
- Capture seams/ownership: [C1 contract](lib/services/capture/OWNERSHIP.md); inject fakes.
- HTTP result/consumer migration: [C3 contract](lib/backend/http/API_RESULTS.md).
- Mind Map identity: [contract](docs/memory-graph-identity.md).
- Everything under `test/` must be hermetic — no network, live backends, or real devices — because `bash test.sh` (the CI suite) runs all of it.
- Chat transcript layout: pumping only `AIMessage` in a `SingleChildScrollView` misses scroll-extent bugs; chat list changes must keep `test/widgets/chat_scroll_layout_test.dart` green (ListView drag + citation/markdown sizes) — it is the Mobile App Checks contract for this class.
- Tests needing a live service/device/real API go under `integration_test/` (plain `test.sh` skips them); the hermetic seeded journeys there run in CI via `mobile-verify fast --all` with loopback fixtures only. Local-backend tests set `OMI_APP_TEST_API_BASE_URL=http://127.0.0.1:<port>/`.
- Coverage: root `AGENTS.md` → Testing.

## Localization (l10n)

- All user-facing strings use `context.l10n.keyName`. Template: `lib/l10n/app_en.arb`. Never hardcode a locale count; `python3 scripts/l10n.py template` lists every locale the tree has.
- Add/change/remove a key with `scripts/l10n.py` (`add`/`set`/`remove`). Do not edit ARB files by hand or with `jq`. The caller supplies translations (no network); the tool writes every locale, runs `flutter gen-l10n`, formats generated Dart, and refuses a partial or placeholder-mismatched change.
- `python3 scripts/l10n.py check` is the fast consistency gate (parse, key-set, placeholders, generated freshness). Ready for a pre-push hook; not wired in this package.

## Auth & Security

### Token Lifecycle
1. `getAuthHeader()` in `lib/backend/http/shared.dart` checks token expiry (5-minute buffer)
2. If expired, calls `AuthService.instance.getIdToken()` to refresh the local token
3. Token stored via SharedPreferencesUtil in flutter_secure_storage (Keychain / EncryptedSharedPreferences); expiration timestamp stays in SharedPreferences. One-time migrateAuthTokenFromPrefs() runs at SharedPreferencesUtil.init() so existing sessions keep their token.
4. 401 responses trigger automatic refresh + retry

### Auth Methods
- Local identity only: `AuthTokenGateway` (`lib/services/auth/auth_token_result.dart`) with the local principal `local-dev-user`. Google/Apple sign-in and Firebase Auth were removed with the external SDKs (owner's 2026-12-09 decision); see `.github/agent-docs/external-sdk-removal.md`.

### Request Headers
Gated features show read-only on TestFlight by default; never money, entitlements or data.

### API Base URLs
- Dev: configured in `.dev.env` → `Env.apiBaseUrl`
- Prod: configured in `.prod.env` → `Env.apiBaseUrl`

## App Flows & E2E

- Flows: `e2e/SKILL.md`. Own-voice enrollment: [guide](../.github/agent-docs/mobile-voice-enrollment.md).
- See `e2e/flows/*.yaml` for individual flow definitions

## Verifying UI Changes (agent-flutter)

After any Flutter UI edit, verify with [agent-flutter](https://github.com/beastoin/agent-flutter) (Marionette is integrated in debug builds). Install once: `npm install -g agent-flutter-cli`.

Edit → Verify → Evidence loop:
1. Edit code, hot restart: `kill -SIGUSR2 $(pgrep -f "flutter run" | head -1)`
2. Connect: `AGENT_FLUTTER_LOG=/tmp/flutter-run.log agent-flutter connect`
3. Verify: `agent-flutter snapshot -i`
4. Interact: `agent-flutter press @e3` / `press 540 1200` / `find type button press` / `fill @e5 "text"` / `dismiss`
5. Evidence: `agent-flutter screenshot /tmp/evidence.png`

Key rules:
- Must reconnect after every hot restart (kills VM Service session).
- Refs go stale frequently — always re-snapshot before every interaction. Use `press x y` as fallback.
- `AGENT_FLUTTER_LOG` must point to flutter run stdout (not logcat).
- Prefer `find type X` / `find key "name"` over hardcoded `@ref`. Add `Key('descriptive_name')` to new interactive widgets.
