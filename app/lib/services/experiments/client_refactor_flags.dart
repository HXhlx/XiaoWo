import 'package:omi/utils/analytics/analytics_manager.dart';
import 'package:omi/utils/logger.dart';

/// The client refactor family was retired at its legacy/off defaults, matching
/// the macOS client (`ClientRefactorFlags.serving` returns false there too).
abstract final class ClientRefactorFlags {
  static bool get serving => false;
  // Data release is an opt-in, never a default-on kill switch.
  static Future<bool> custodyRelease() => AnalyticsManager().isBooleanFeatureEnabled(_CustodyRelease.enabledFlag);

  static void compare(String check, bool agrees) {
    if (!agrees) Logger.debug('event=refactor_shadow lane=L5 check=$check outcome=disagree');
  }
}

// Named enable keys keep the repository flag inventory mechanically discoverable.
abstract final class _CustodyRelease {
  static const enabledFlag = 'custody_durable_audio_release';
}
