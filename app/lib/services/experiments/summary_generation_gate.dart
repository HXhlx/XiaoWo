import 'package:flutter/foundation.dart';

/// Client presentation gate for the conversation-detail summary redesign: the "Not summarized yet"
/// card, the "Summarize with" template sheet, the summary source chips and the inline failure
/// cards. The rollout was retired at its default-off behavior.
abstract final class SummaryGenerationV2Gate {
  static final ValueNotifier<bool> _enabled = ValueNotifier<bool>(false);

  /// Tests may still exercise the retained redesign widgets; production always stays off.
  @visibleForTesting
  static bool? debugOverride;

  static bool get isEnabled => debugOverride ?? false;

  static ValueListenable<bool> get listenable => _enabled;

  static Future<bool> refresh({Future<bool> Function(String key)? readFlag}) async => false;
}
