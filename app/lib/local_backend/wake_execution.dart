import 'package:flutter/widgets.dart';

import 'package:omi/app_globals.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/services/notifications.dart';
import 'package:omi/services/notifications/notification_interface.dart';

/// The notification id of the wake notification. A later wake replaces the
/// previous one instead of stacking up.
const int kWakeNotificationId = 9001;

/// The notification id of the "enrol your voice first" prompt. It replaces
/// itself too, so the reader is told once and not every time.
const int kWakeEnrollmentNotificationId = 9002;

/// What a confirmed owner wake starts: 小蜗 says it is awake, and a tap on
/// the notification opens the chat.
///
/// A wake by somebody else stays silent: no notification, no sound, nothing
/// that interrupts the room. The settings page shows the refusal count
/// instead.
Future<void> announceOwnerWake({NotificationInterface? notifications}) async {
  final service = notifications ?? NotificationService.instance;
  final strings = await _wakeStrings();
  try {
    await service.createNotification(
      title: strings?.wakeWordNotificationTitle ?? '小蜗已唤醒',
      body: strings?.wakeWordNotificationBody ?? '点按开始语音对话。',
      notificationId: kWakeNotificationId,
      payload: const {'navigate_to': '/chat'},
    );
  } catch (_) {
    // A missing permission must not take the wake down with it.
  }
}

/// Tells the reader that the wake was refused because no owner voiceprint is
/// enrolled. Called once: a repeated prompt would be the intrusion the
/// refusal rule forbids.
Future<void> promptOwnerVoiceprintMissing({NotificationInterface? notifications}) async {
  final service = notifications ?? NotificationService.instance;
  final strings = await _wakeStrings();
  try {
    await service.createNotification(
      title: strings?.wakeVoiceprintMissingTitle ?? '请先录入主人声纹',
      body: strings?.wakeVoiceprintMissingBody ?? '小蜗助手需要主人声纹，才能确认是主人在叫它。',
      notificationId: kWakeEnrollmentNotificationId,
      payload: const {'navigate_to': '/settings/voiceprint'},
    );
  } catch (_) {
    // A missing permission must not take the wake down with it.
  }
}

/// The localized wake strings.
///
/// A context is used when there is one. The wake usually happens with the
/// app in the background, where there is none, so the saved locale's strings
/// are loaded directly.
Future<AppLocalizations?> _wakeStrings() async {
  final context = globalNavigatorKey.currentContext;
  if (context != null) {
    try {
      return AppLocalizations.of(context);
    } catch (_) {
      // No localizations above this context; fall through to the saved locale.
    }
  }
  final code = SharedPreferencesUtil().getString('app_locale');
  if (code.isEmpty) return null;
  try {
    return await AppLocalizations.delegate.load(Locale(code));
  } catch (_) {
    return null;
  }
}
