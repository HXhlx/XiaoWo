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

/// Whether Developer Settings is visible in this build.
///
/// The local fork hides the page from ordinary readers. A debug build, or a
/// build where the Conversation Developer Tools switch (`devModeEnabled`) was
/// already enabled, keeps it reachable for diagnostics. That switch lives
/// inside Developer Settings, so a reader who never enabled it cannot reach the
/// page to turn it on. Upstream builds always show it.
bool showsDeveloperSettings({
  required bool localFork,
  required bool debugBuild,
  required bool devModeEnabled,
}) =>
    !localFork || debugBuild || devModeEnabled;

/// Whether a cold start loads billing and cloud-integration state.
///
/// Those calls serve paid plans and third-party integrations only, both hidden
/// in the local fork. The flag is a parameter so a test can check both branches
/// without a compile-time define.
bool loadsPaidStartupSurfaces({required bool localFork}) => !localFork;

/// Whether a fresh install auto-uploads offline recordings by default.
///
/// The account-free local fork must keep audio on the device until the user
/// opts in; upstream keeps its historical opt-out default. Explicit values
/// the user saved are read from preferences and always win over this default.
bool autoSyncOfflineRecordingsDefault({required bool localFork}) => !localFork;
