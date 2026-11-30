import 'dart:async';

import 'package:awesome_notifications/awesome_notifications.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'package:omi/app_globals.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/local_backend/sherpa_kws_surface.dart';
import 'package:omi/pages/chat/chat_route.dart';
import 'package:omi/pages/chat/page.dart';
import 'package:omi/services/services.dart';
import 'package:omi/utils/logger.dart';

/// Thin storefront over a sherpa keyword session so tests can fake hits.
abstract class WakeSpotter {
  String? accept(Uint8List pcm16);
  void dispose();
}

class SherpaWakeSpotter implements WakeSpotter {
  SherpaWakeSpotter(this._session);
  final SherpaKwsSession _session;
  @override
  String? accept(Uint8List pcm16) => _session.accept(pcm16);
  @override
  void dispose() => _session.dispose();
}

/// Every side effect the wake listener needs, injectable per test.
class WakeWordDeps {
  const WakeWordDeps({
    required this.enabled,
    required this.modelReady,
    required this.createSpotter,
    required this.startMic,
    required this.stopMic,
    required this.foreground,
    required this.openVoiceChat,
    required this.notifyBackground,
    this.now,
  });

  final Future<bool> Function() enabled;
  final Future<bool> Function() modelReady;
  final Future<WakeSpotter> Function() createSpotter;
  final Future<void> Function(void Function(Uint8List pcm) onPcm) startMic;
  final void Function() stopMic;
  final bool Function() foreground;
  final Future<void> Function() openVoiceChat;
  final Future<void> Function() notifyBackground;
  final DateTime Function()? now;
}

/// Foreground/background wake-word spotting for the local build. Owns the
/// native mic stream while nothing else records; during a capture session it
/// yields the mic and decodes the capture controller's audio tap instead.
/// A hit opens chat voice in the foreground, or posts a notification in the
/// background (platforms forbid background app bring-up).
class WakeWordListener {
  WakeWordListener._(this.deps) : hooksArbiter = true;
  WakeWordListener.forTest({required this.deps}) : hooksArbiter = false;

  final WakeWordDeps deps;
  final bool hooksArbiter;

  static WakeWordListener? _instance;
  static WakeWordListener get instance => _instance ??= WakeWordListener._(_defaultDeps());

  WakeSpotter? _spotter;
  bool _running = false;
  bool _suspended = false;
  bool _micOpen = false;
  bool _starting = false;
  DateTime? _lastHit;
  void Function(void Function(List<int>))? _tapAdd;
  void Function(void Function(List<int>))? _tapRemove;
  bool Function()? _micBusy;
  bool _arbiterHooked = false;

  /// Localized strings for the background notification, injected by AppShell.
  static String? backgroundNotificationTitle;
  static String? backgroundNotificationBody;

  @visibleForTesting
  bool get isRunning => _running;

  static WakeWordDeps _defaultDeps() {
    final prefs = SharedPreferencesUtil();
    return WakeWordDeps(
      enabled: () async => prefs.kwsEnabled && prefs.ownerVoiceprintRecorded,
      modelReady: () => isOnDeviceModelDownloaded('local-kws'),
      createSpotter: () async => SherpaWakeSpotter((await SherpaKws.open()).createSession()),
      startMic: (onPcm) => ServiceManager.instance().wakeMic.start(onByteReceived: onPcm),
      stopMic: () => ServiceManager.instance().wakeMic.stop(),
      foreground: () => WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
      openVoiceChat: _openVoiceChat,
      notifyBackground: _notifyBackground,
    );
  }

  /// The default deps run through ServiceManager's wake MicArbiter owner:
  /// every other stack preempts the listener and the listener resumes when
  /// they release the mic. Test instances skip this wiring.
  void _hookArbiterIfNeeded() {
    if (_arbiterHooked) return;
    _arbiterHooked = true;
    final arbiter = ServiceManager.instance().micArbiter;
    arbiter.registerPreemptible('wake', _onPreempted);
    arbiter.registerAvailable('wake', _onMicAvailable);
  }

  /// Another stack wants the mic; ours must stop first. The Arbiter holds the
  /// acquisition until this completes and suppresses the available callback.
  Future<void> _onPreempted() async {
    if (!_running) return;
    deps.stopMic();
    _micOpen = false;
  }

  /// The mic is free again after another stack released it: reopen our session
  /// unless we are suspended for capture or deliberately stopped.
  Future<void> _onMicAvailable() async {
    if (!_running || _suspended || _micOpen) return;
    try {
      await deps.startMic(_onFrame);
      _micOpen = true;
    } catch (e) {
      Logger.debug('wake: resume failed: $e');
    }
  }

  void attachCaptureTap({
    required void Function(void Function(List<int>) listener) add,
    required void Function(void Function(List<int>) listener) remove,
  }) {
    _tapAdd = add;
    _tapRemove = remove;
  }

  /// True while a live capture session owns the native phone mic; starting a
  /// second session would steal its callbacks.
  void attachCaptureBusy(bool Function() busy) => _micBusy = busy;

  Future<void> start() async {
    if (_running || _starting) return;
    _starting = true;
    try {
      if (!await deps.enabled() || !await deps.modelReady()) return;
      try {
        _spotter = await deps.createSpotter();
      } catch (e) {
        Logger.debug('wake: spotter unavailable: $e');
        return;
      }
      _running = true;
      if (hooksArbiter) _hookArbiterIfNeeded();
      if (_micBusy?.call() ?? false) {
        // Capture already owns the mic: decode its tap until it stops, then
        // resumeAfterCapture opens our own session.
        _suspended = true;
        _tapAdd?.call(_onCaptureBytes);
        return;
      }
      try {
        await deps.startMic(_onFrame);
        _micOpen = true;
      } catch (e) {
        // Another stack holds the mic; the arbiter's available callback
        // reopens ours when it releases.
        Logger.debug('wake: mic busy at start: $e');
      }
    } finally {
      _starting = false;
    }
  }

  Future<void> refresh() async {
    await stop();
    await start();
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    _suspended = false;
    _micOpen = false;
    _tapRemove?.call(_onCaptureBytes);
    deps.stopMic();
    _spotter?.dispose();
    _spotter = null;
  }

  /// A capture session wants the mic: stop ours and decode its frames instead.
  Future<void> suspendForCapture() async {
    if (!_running || _suspended) return;
    _suspended = true;
    _micOpen = false;
    deps.stopMic();
    _tapAdd?.call(_onCaptureBytes);
  }

  Future<void> resumeAfterCapture() async {
    if (!_running || !_suspended) return;
    _suspended = false;
    _tapRemove?.call(_onCaptureBytes);
    try {
      await deps.startMic(_onFrame);
      _micOpen = true;
    } catch (e) {
      // Another stack may have grabbed the mic between stop and resume; the
      // arbiter's available callback reopens ours when it releases.
      Logger.debug('wake: resume failed: $e');
    }
  }

  /// Frames tapped out of a live capture session (List<int> PCM16).
  @visibleForTesting
  void onCaptureFrame(List<int> pcm) => _onCaptureBytes(pcm);

  void _onCaptureBytes(List<int> pcm) {
    // Capture is live: a wake hit must not interrupt the recording.
    _feed(pcm, allowTrigger: false);
  }

  void _onFrame(Uint8List pcm) => _feed(pcm, allowTrigger: true);

  void _feed(List<int> pcm, {required bool allowTrigger}) {
    final spotter = _spotter;
    if (!_running || spotter == null || pcm.isEmpty) return;
    final hit = spotter.accept(pcm is Uint8List ? pcm : Uint8List.fromList(pcm));
    if (hit == null || !allowTrigger) return;
    _trigger(hit);
  }

  void _trigger(String hit) {
    final now = deps.now?.call() ?? DateTime.now();
    if (_lastHit != null && now.difference(_lastHit!) < const Duration(milliseconds: 2500)) return;
    _lastHit = now;
    if (deps.foreground()) {
      unawaited(deps.openVoiceChat());
    } else {
      unawaited(deps.notifyBackground());
    }
  }

  /// One-shot: a background hit parks here until the app resumes, then opens
  /// chat voice. Consumed by AppShell on lifecycle resume.
  static bool _pendingOpen = false;

  static Future<void> consumePendingOpen() async {
    if (!_pendingOpen) return;
    _pendingOpen = false;
    await _openVoiceChat();
  }

  @visibleForTesting
  Future<void> debugSettle() => Future<void>.delayed(Duration.zero);

  static Future<void> _openVoiceChat() async {
    final context = globalNavigatorKey.currentContext;
    if (context == null) return;
    openChatSheet(context, const ChatPage(isPivotBottom: false, autoStartVoice: true));
  }

  static Future<void> _notifyBackground() async {
    _pendingOpen = true;
    final title = backgroundNotificationTitle;
    final body = backgroundNotificationBody;
    if (title == null || body == null) return;
    try {
      if (!await AwesomeNotifications().isNotificationAllowed()) return;
      await AwesomeNotifications().createNotification(
        content: NotificationContent(
          id: 7,
          channelKey: 'channel',
          actionType: ActionType.Default,
          title: title,
          body: body,
          wakeUpScreen: true,
        ),
      );
    } catch (e) {
      Logger.debug('wake: background notification failed: $e');
    }
  }
}
