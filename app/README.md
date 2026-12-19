# 小蜗 App

> 本项目基于 [omi](https://github.com/BasedHardware/omi)(BasedHardware,MIT)二次开发。

The Flutter app transcribes speech and organizes conversations. It connects to a configured remote service or runs the Dart backend on the device. This fork ships no separate server.

## Home processing placement

Processing rows appear on Home only on the user's current local day. Older pending
recordings appear under Processing in Activity (the Home bell); tapping a row opens
its conversation. Finished recordings return to their recorded day on Home and leave
the pending list. Search and folder results retain their exact matches.

The server classifies `home_step` without choosing a timezone. The existing
default-on `HOME_STEP_PROJECTION` switch also controls `home_processing_today` in
`GET /v1/pending-work`; setting it off restores all-day Home processing placement
without an app release. No processing jobs or stored conversations are changed.
Contract coverage: `test/unit/processing_today_test.dart` and
`test/widgets/processing_today_render_test.dart`.

## Quick Setup

Build 小蜗 from this repository. Project setup lives in the root [README](../README.md) and the [app guide](AGENTS.md).

Before getting started, make sure your device is connected and unlocked. If you're using an iPhone, ensure that Developer Mode is enabled — you can toggle this in the iPhone settings. For Android devices, make sure the device is connected and USB debugging is enabled in Developer Options

1. Navigate to the app directory:
   ```bash
   cd app
   ```

2. Run the setup script for your platform:
   ```bash
   # macOS with Xcode: iOS
   bash setup.sh ios

   # macOS/Linux: Android
   bash setup.sh android
   ```

   ```powershell
   # Windows PowerShell: Android
   .\setup\scripts\setup.ps1 android
   ```

   iOS setup requires macOS/Xcode, so Windows developers should use the Android setup path.

3. The PowerShell iOS path (`.\setup\scripts\setup.ps1 ios`) pulls development certificates with `fastlane match`. It uses the upstream `BasedHardware/omi-community-certs` repository over GitHub SSH. Only that path needs GitHub SSH access. If you use that path, load your SSH key. For example, run `ssh-add` and enter your passphrase when prompted. The Android local setup paths and `bash setup.sh ios` do not run this certificate pull.

4. To run the Android dev build with the in-process Dart backend on a connected device or emulator, run this from `app/`.
   ```bash
   defines=(
     --dart-define=OMI_APP_PROFILE=local_dev
     --dart-define=OMI_LOCAL_FORK=true
     --dart-define=OMI_EMBEDDED_BACKEND=true
     --dart-define=OMI_API_BASE_URL=http://127.0.0.1:8100/
   )
   bash scripts/validate_mobile_build_config.sh --flavor dev --profile local_dev --require-explicit-defines "${defines[@]}" && flutter run --flavor dev "${defines[@]}"
   ```
   The validation must pass before `flutter run` starts. `flutter run` installs and runs the app on the connected device or emulator. To target a configured remote service instead, omit `--dart-define=OMI_EMBEDDED_BACKEND=true` and set `--dart-define=OMI_API_BASE_URL` to that service.


### Verifying changes

The hermetic suite is the fast path for app changes (no device, no
credentials — loopback fixtures and synthetic data only):

```bash
bash test.sh                                  # all unit/widget tests
flutter test test/unit/                       # one directory
```

Everything under `test/` is offline and loopback-only; CI runs the same
suite in the `journeys-hermetic` lane when app inputs change.

### Building and Deploying to iPhone

To build and deploy the app to an iPhone so it can run independently from your laptop:

The quick path is the setup wrapper with an AOT build mode:
```bash
OMI_MOBILE_BUILD_MODE=profile bash setup.sh ios   # or release
```
A plain `bash setup.sh ios` installs a debug (JIT) build, which iOS only lets run
while `flutter run` is attached; opened from the Home Screen it shows a notice
explaining that instead of starting.

Manual equivalent:

1. Build the iOS app with release mode and specific flavor:
   ```bash
   # After the normal setup has seeded the iOS/Firebase files:
   source setup.sh
   setup_app_env local_dev "$LOCAL_API_BASE_URL"
   export OMI_DART_DEFINES="$(bash scripts/local_dev_dart_defines.sh | paste -sd, -)"
   bash scripts/validate_mobile_build_config.sh --flavor dev --profile local_dev --require-explicit-defines
   define_args=()
   for define in ${OMI_DART_DEFINES//,/ }; do define_args+=("--dart-define=$define"); done
   flutter build ios --flavor dev --release "${define_args[@]}" \
     --dart-define=OMI_API_BASE_URL="$LOCAL_API_BASE_URL" \
     --dart-define=OMI_FIREBASE_AUTH_EMULATOR_HOST="$LOCAL_DEV_HOST"
   ```
   This produces an .app bundle at:
   ```
   build/ios/iphoneos/Runner.app
   ```

2. **Install directly from the .app bundle (recommended for local device install):**
   ```bash
   ios-deploy --bundle build/ios/iphoneos/Runner.app --debug
   ```
   This will install the app directly to your connected iPhone.

Once installed, the app will run on your iPhone independently from your development machine.

## Upstream Omi reference

The [upstream AppSetup guide](https://docs.omi.me/doc/developer/AppSetup) documents upstream Omi setup. It is reference material only and separate from 小蜗's build.

### Mobile beta / dogfood (upstream Omi)

The mobile beta is an explicit production-data profile. It uses the production
Firebase project and user IDs, but routes serving traffic to
`https://api.omiapi.com/`, matching the macOS beta serving plane:

```bash
export FIREBASE_SERVICE_ACCOUNT_KEY=/secure/path/to/firebase-service-account.json
bash setup.sh ios beta

# Android beta uses the existing prod flavor and package
bash setup.sh android beta
```

The Firebase service account must be able to generate the production mobile
configuration, and the beta bundle ID must be registered with both Firebase and
the Apple team. Override the default bundle ID with
`OMI_MOBILE_BETA_BUNDLE_ID` when your team uses a different registered ID. The
beta build uses the `mobile_beta` profile and the `omi-beta://auth/callback`
scheme. Product traffic uses the beta serving API, while Google and Apple OAuth
remain on `https://api.omi.me/`; the beta must not be treated as a local-emulator
build.

## Need Help?

- 💬 (小蜗社区渠道待定)

Processing placement compatibility: the backend must explicitly confirm `home_processing_today: true`; missing fields, failed reads, 404s and account changes keep prior Home placement. The recorded start day is authoritative, including captures crossing midnight. David relay 9e09f1: every failed conversation stays off Home and is listed with retry in Activity; switch off restores the previous failed Home row. Episode membership from `episode_id` is honored before the episode fetch arrives.

Failed-row surface scope (relay 9e09f1): mobile Home and Activity changed. Web `/home` is chat/tasks/goals and has no conversation rows; its `/conversations` gallery is a separate destination. macOS uses separate Swift presentation, not Flutter Home rows. Neither web nor macOS UI is changed by this addition. Pending wire types in all clients are regenerated for the optional step.
