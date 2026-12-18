# Referral widget configurations

Use the repository-pinned Flutter 3.47.9 from `app/`:

```sh
flutter test test/widgets/referral/referral_page_test.dart
flutter test --dart-define=OMI_MOBILE_REFERRAL_CAMPAIGN=true test/widgets/referral/referral_page_test.dart
flutter test --dart-define=OMI_MOBILE_REFERRAL_CAMPAIGN=false test/widgets/referral/referral_page_test.dart
```

Run these in both the default build and the local-fork build
(`--dart-define=OMI_LOCAL_FORK=true --dart-define=OMI_EMBEDDED_BACKEND=true`).
Every configuration runs the full suite with no skips; the old skipped-test
description no longer applies. Campaign widget tests use the page's
`@visibleForTesting` test constructor with the gate explicitly enabled or
disabled, and one normal-constructor test injects a fake session and checks
session creation and UI against the compiled default (`!localFork`) or an
explicit `OMI_MOBILE_REFERRAL_CAMPAIGN` value, with any other value falling back
to the default. Local MUX runs also follow its resource preflight and build-slot
guards.
