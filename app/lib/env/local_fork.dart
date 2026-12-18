/// LOCAL ADAPT: the 小蜗 mobile build has no account UI.
///
/// Defaults to false so upstream builds and tests keep the upstream behavior.
/// The local-fork APK is built with `--dart-define=OMI_LOCAL_FORK=true`.
const bool localFork = bool.fromEnvironment('OMI_LOCAL_FORK');

/// The invisible fixed identity the local-fork build runs as.
const String localForkUid = 'local-dev-user';

/// Whether the consent step offers the "use a different account" switch.
///
/// The account-free build has no second account to switch to, so it never
/// shows the button. The flag is an argument because [localFork] is a
/// compile-time constant: a test cannot set it, but it can check both
/// branches of this decision.
bool showsAccountSwitch({required bool localFork}) => !localFork;

/// Whether a cold start opens the onboarding wrapper directly.
///
/// The account-free build signs its invisible identity in during bootstrap,
/// so it has no sign-in surface to wait for and must not sit behind the
/// signed-in account gates that decide between Home and onboarding.
bool opensOnboardingWrapper({required bool localFork}) => localFork;

/// Whether the local-only recording rows (the phone mic and the headset mic)
/// show in Settings.
///
/// They belong to the account-free local build on Android: the phone mic
/// journals into the batch lane there, and the headset microphone is the
/// default capture device once a headset is connected. A build without the
/// account-free define hides them, which is the second symptom of that
/// missing define.
bool showsLocalRecordingToggles({required bool localFork, required bool isAndroid}) => localFork && isAndroid;

/// Whether chat may stay usable with no network interface.
///
/// Only the local fork with a downloaded on-device LLM can answer offline.
/// A cloud route (or a local model that is not downloaded yet) keeps the
/// upstream connectivity gate, so sending is still disabled without a link.
bool allowsOfflineChat({required bool localFork, required bool localModelReady}) => localFork && localModelReady;

/// Whether the "What's New" row appears in Help & About.
///
/// The fork has no changelog service: the row used to open a sheet, get an
/// empty list and pop with no feedback. The separate "Check for Updates" row
/// remains the in-app update surface.
bool showsWhatsNew({required bool localFork}) => !localFork;
