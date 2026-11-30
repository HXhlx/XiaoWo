/// Client presentation gate for on-device transcription once live hours run out (the at-cap
/// choice sheet, model setup, schedule, queue banner, provenance and settings). The rollout was
/// retired at its default-off behavior, so every existing surface stays unchanged.
abstract final class OnDeviceOverflowGate {
  static Future<bool> read({
    Future<bool> Function(String key)? readFlag,
  }) async => false;
}
