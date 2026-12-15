import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:omi/backend/schema/geolocation.dart';
import 'package:omi/services/capture/conversation_location_capture.dart';
import 'package:omi/services/compliance/sensitive_consent_service.dart';

/// One phone-microphone recording's place (owner decision 2026-12-11: phone-mic
/// conversations record where they were made, on both lanes).
///
/// Each recording gets one capture at its start through the same permission and
/// foreground channel the live path uses. It never prompts — a recording flow
/// that asked for location would be a new prompt — and never throws: no
/// permission, the system location switch off, or no fix all resolve null, and
/// the recording completes without a place.
///
/// The system hands out no fresh fix while the app is in the background, so the
/// last fix taken in the foreground is kept. A recording starting within
/// [maxCacheAge] of it reuses it; older is left empty. Thirty minutes: a
/// phone-mic recording usually happens where the person already was minutes
/// earlier, while anything longer (a commute, an errand across town) has
/// already moved them somewhere else.
class PhoneMicLocation {
  PhoneMicLocation({ConversationLocationCapture? capture, DateTime Function()? now})
      : this.reads(
          () => (capture ??
                  ConversationLocationCapture(
                    hasConsent: () => SensitiveConsentService.instance.hasConsent(SensitiveInfoType.location),
                  ))
              .capture(promptIfDenied: false),
          now: now,
        );

  /// Test seam: a location reader instead of the real capture.
  @visibleForTesting
  PhoneMicLocation.reads(RecordingLocationReader read, {DateTime Function()? now})
      : _read = read,
        _now = now ?? DateTime.now;

  static const maxCacheAge = Duration(minutes: 30);

  /// The last place taken in the foreground, shared by every recorder so a
  /// background recording can reuse what a foreground one (or a live session)
  /// took a moment earlier.
  static Geolocation? _lastForegroundFix;

  /// Remembers a fix the live session obtained while the app was in front.
  static void rememberForegroundFix(Geolocation? geolocation) => _lastForegroundFix = geolocation;

  final RecordingLocationReader _read;
  final DateTime Function() _now;

  final Map<String, Future<Geolocation?>> _pending = {};

  /// Starts this recording's one capture; idempotent per recording id. A newer
  /// recording drops the previous one's pending work.
  Future<Geolocation?> begin(String recordingSessionId) {
    final existing = _pending[recordingSessionId];
    if (existing != null) return existing;
    _pending.clear();
    return _pending[recordingSessionId] = _capture();
  }

  Future<Geolocation?> _capture() async {
    try {
      final fix = await _read();
      if (fix != null) {
        rememberForegroundFix(fix);
        return fix;
      }
    } catch (_) {
      // Location is best effort: the recording proceeds without it.
    }
    return _freshCache();
  }

  Geolocation? _freshCache() {
    final cached = _lastForegroundFix;
    final time = cached?.time;
    if (cached == null || time == null) return null;
    final age = _now().toUtc().difference(time.toUtc());
    return age.isNegative || age > maxCacheAge ? null : cached;
  }
}

typedef RecordingLocationReader = Future<Geolocation?> Function();
