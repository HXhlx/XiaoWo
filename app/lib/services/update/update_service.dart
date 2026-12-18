/// The runtime behind the local fork's update channel.
///
/// The local fork is published on the website instead of a store, so the app asks
/// `xiaowozhushou.icu/version.json` whether a newer build exists. Every other build keeps the
/// store upgrader and never touches this.
library;

import 'package:package_info_plus/package_info_plus.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/env/local_fork.dart';
import 'package:omi/ui/prompts/prompt_queue.dart';

import 'update_check_policy.dart';
import 'update_check_result.dart';
import 'update_checker.dart';
import 'update_prompt.dart';

/// The update flow the About page runs: check first, open the download when the user taps.
///
/// The two steps are seams so a test can run the flow without a network or a browser.
class UpdateFlow {
  const UpdateFlow({required this.check, this.openUrl = openUpdateDownload});

  /// Runs the check and returns what it found.
  final Future<UpdateCheckResult> Function() check;

  /// Opens the APK link in the browser. The user installs the APK by hand.
  final Future<bool> Function(Uri uri) openUrl;
}

/// The app-side update channel of the local fork.
class UpdateService {
  UpdateService({UpdateChecker? checker, DateTime Function()? now, bool? localForkBuild})
      : _checker = checker ?? UpdateChecker(manifestUrl: Uri.parse(manifestUrl)),
        _now = now ?? DateTime.now,
        _localForkBuild = localForkBuild ?? localFork;

  /// The instance the app uses.
  static final UpdateService instance = UpdateService();

  /// Where the website publishes the release manifest.
  ///
  /// HTTPS: the site serves a Let's Encrypt certificate that acme.sh renews.
  /// The manifest holds no secrets.
  static const String manifestUrl = 'https://xiaowozhushou.icu/version.json';

  /// Where the time of the last automatic check is remembered.
  static const String lastCheckAtKey = 'local_fork_update_last_check_at';

  /// When the automatic check may run.
  static const UpdateCheckPolicy policy = UpdateCheckPolicy();

  final UpdateChecker _checker;
  final DateTime Function() _now;

  /// Whether this build is the local fork, the only build with an update channel.
  final bool _localForkBuild;

  /// The checker this service reads the manifest with.
  UpdateChecker get checker => _checker;

  /// The flow the About page runs.
  UpdateFlow get flow => UpdateFlow(check: checkNow, openUrl: openUpdateDownload);

  /// The build number of the running app, or null when it cannot be read.
  ///
  /// The number comes from the installed package; the compile-time define is the fallback for a
  /// build that cannot read its own manifest.
  Future<int?> currentBuildNumber() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final parsed = int.tryParse(info.buildNumber.trim());
      if (parsed != null) return parsed;
    } catch (_) {
      // Fall through to the compile-time define.
    }
    return int.tryParse(const String.fromEnvironment('OMI_BUILD_NUMBER').trim());
  }

  /// Runs a check now, ignoring the throttle. This is what the "check for updates" row runs.
  Future<UpdateCheckResult> checkNow() async {
    final buildNumber = await currentBuildNumber();
    if (buildNumber == null) {
      return const UpdateCheckFailed('the build number of this app is unknown');
    }
    return _checker.check(currentVersionCode: buildNumber);
  }

  /// The automatic check that runs after the app starts.
  ///
  /// Silent: a failure is swallowed, and the prompt is queued so it never lands on top of a
  /// recording or a call. The throttle is asked first, so a build opened often asks at most once
  /// a day. Only the local fork has an update channel; every other build returns at once.
  Future<void> checkOnStartupAndPrompt() async {
    if (!_localForkBuild) return;
    final now = _now();
    final lastCheckAt = readLastCheckAt();
    if (!policy.shouldCheckAutomatically(localFork: _localForkBuild, lastCheckedAt: lastCheckAt, now: now)) return;
    // The attempt counts, so a build that has no network does not ask on every start.
    await writeLastCheckAt(now);
    final result = await checkNow();
    if (result is! UpdateAvailable) return;
    final manifest = result.manifest;
    if (!manifest.hasDownload) return;
    PromptQueue.instance.enqueue(
      'local-fork-update',
      PromptPriority.normal,
      show: (context) => showUpdateAvailablePrompt(context, manifest),
    );
  }

  /// When the last automatic check ran, or null when there was none.
  DateTime? readLastCheckAt() {
    final raw = SharedPreferencesUtil().getString(lastCheckAtKey);
    if (raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  /// Remembers when the last automatic check ran.
  Future<void> writeLastCheckAt(DateTime when) async {
    await SharedPreferencesUtil().saveString(lastCheckAtKey, when.toIso8601String());
  }
}
