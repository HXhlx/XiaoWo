import 'dart:async';
import 'dart:typed_data';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/sherpa_kws_surface.dart';
import 'package:omi/local_backend/sherpa_voiceprint_surface.dart';
import 'package:omi/local_backend/wake_gate_engine.dart';
import 'package:omi/local_backend/wake_kws_worker.dart';
import 'package:omi/local_backend/wake_owner_gate.dart';
import 'package:omi/local_backend/wake_word.dart';

/// The wake listener: the local build's link between the capture's audio and
/// the owner gate, plus the runtime holder the settings switch reaches.
///
/// The listener owns the spotter's lifetime, not the capture's: the capture
/// path is only a tap it listens to, and the tap goes away with the runtime
/// — so with the switch off, or the model missing, the capture sees nothing.

/// Opens the keyword spotter. Null when the model could not be loaded.
typedef WakeSpotterFactory = Future<WakeKwsSpotter?> Function({
  required String modelDir,
  required String keywordsLine,
  required Future<void> Function(Uint8List windowPcm) onWindow,
  required void Function(String keyword) onKeyword,
});

/// The directory of the downloaded `local-kws` model. Throws when the model
/// is not there.
typedef WakeModelDirectory = Future<String> Function();

/// The wake listener: the local build's link between the capture's audio and
/// the owner gate.
///
/// It watches the capture's device audio for the wake phrase. When the phrase
/// is recognised, the audio window around it goes to the gate, and the gate
/// decides whether the owner's own voice started it. Everything else about
/// the capture — recording, transcription, diarization — is untouched.
class WakeKwsListener {
  WakeKwsListener({
    required this.gate,
    required this.openSpotter,
    this.modelDirectory = SherpaKws.modelDirectory,
  });

  /// Decides whether a recognised wake may start an execution.
  final WakeOwnerGate gate;

  /// Opens the spotter. The seam that keeps the model out of the tests.
  final WakeSpotterFactory openSpotter;

  /// Where the downloaded model lives. Throws when it is not downloaded.
  final WakeModelDirectory modelDirectory;

  WakeKwsSpotter? _spotter;
  bool _verifying = false;

  /// True while the spotter is running.
  bool get listening => _spotter != null;

  /// Starts the spotter.
  ///
  /// False when the model is not downloaded or could not be opened: the caller
  /// then keeps the wake feature off, and nothing about the capture changes.
  Future<bool> start() async {
    if (_spotter != null) return true;
    final String modelDir;
    try {
      modelDir = await modelDirectory();
    } catch (_) {
      return false;
    }
    final prefs = SharedPreferencesUtil();
    final String keywords;
    try {
      keywords = buildKwsKeywords(display: prefs.wakeWordDisplay, tokens: prefs.wakeWordTokens);
    } catch (_) {
      return false;
    }
    final spotter = await openSpotter(
      modelDir: modelDir,
      keywordsLine: keywords,
      onWindow: _onWindow,
      onKeyword: _onKeyword,
    );
    if (spotter == null) return false;
    _spotter = spotter;
    gate.noteListening();
    return true;
  }

  /// Feeds one device packet to the spotter.
  void acceptPacket(List<int> packet, BleAudioCodec codec) {
    _spotter?.feed(packet, codec);
  }

  /// The wake phrase was recognised: a window is being collected.
  void _onKeyword(String keyword) {
    gate.noteWake();
  }

  /// The window is ready: the gate decides.
  Future<void> _onWindow(Uint8List window) async {
    if (_verifying) return;
    _verifying = true;
    try {
      await gate.verify(window);
    } finally {
      _verifying = false;
    }
  }

  /// Stops the spotter.
  void dispose() {
    _spotter?.close();
    _spotter = null;
  }
}

/// The wake listener the app is running right now.
///
/// The capture composition owns one of these and keeps it in step with the
/// wake switch: on when the switch is on and the model is downloaded, off
/// otherwise. The switch in the settings page reaches it here, so turning
/// the wake word on takes effect without a restart.
class WakeKwsRuntime {
  WakeKwsRuntime({
    required this.addTap,
    required this.removeTap,
    required this.codec,
    this.buildListener,
    this.isEnabled,
    this.onAccepted,
    this.onRejected,
    this.log,
  });

  /// Installs the capture's device-audio tap.
  final void Function(void Function(List<int> packet) listener) addTap;

  /// Removes the capture's device-audio tap.
  final void Function(void Function(List<int> packet) listener) removeTap;

  /// The codec the capture is streaming.
  final BleAudioCodec Function() codec;

  /// Builds the listener. The seam that keeps the model out of the tests.
  final WakeKwsListener Function(WakeOwnerGate gate)? buildListener;

  /// Whether the wake switch is on. Reads the preference by default.
  final bool Function()? isEnabled;

  /// What an accepted wake starts.
  final Future<void> Function(WakeGateDecision decision)? onAccepted;

  /// What a refused wake does. Silent by default: a refusal must not
  /// interrupt the room.
  final Future<void> Function(WakeGateDecision decision)? onRejected;

  /// Local-only log line for the gate.
  final void Function(String event, Map<String, Object?> fields)? log;

  /// The running runtime, if any. The settings switch reaches it here.
  static WakeKwsRuntime? instance;

  WakeKwsListener? _listener;
  void Function(List<int> packet)? _tap;

  /// True while the spotter is running.
  bool get listening => _listener?.listening ?? false;

  Future<void>? _syncing;

  /// Brings the runtime in line with the wake switch.
  ///
  /// Off, or the model missing: nothing is started and the capture path is
  /// left exactly as it was. Two callers at once (the settings switch and a
  /// fresh enrolment) share one pass: a second spotter would double the
  /// wake hits.
  Future<void> sync() {
    final pending = _syncing;
    if (pending != null) return pending;
    final future = _sync();
    _syncing = future;
    return future.whenComplete(() {
      if (identical(_syncing, future)) _syncing = null;
    });
  }

  Future<void> _sync() async {
    if (!_enabled) {
      await disable();
      return;
    }
    if (_listener != null) return;
    final gate = buildWakeOwnerGate(onAccepted: onAccepted, onRejected: onRejected, log: log);
    final listener = (buildListener ?? _defaultListener)(gate);
    if (!await listener.start()) return;
    _listener = listener;
    void onPacket(List<int> packet) => listener.acceptPacket(packet, codec());
    _tap = onPacket;
    addTap(onPacket);
  }

  /// Stops the listener and removes the tap.
  Future<void> disable() async {
    final tap = _tap;
    if (tap != null) removeTap(tap);
    _tap = null;
    _listener?.dispose();
    _listener = null;
  }

  bool get _enabled => isEnabled?.call() ?? SharedPreferencesUtil().kwsEnabled;

  /// The production listener.
  WakeKwsListener _defaultListener(WakeOwnerGate gate) => WakeKwsListener(
        gate: gate,
        openSpotter: ({
          required String modelDir,
          required String keywordsLine,
          required Future<void> Function(Uint8List windowPcm) onWindow,
          required void Function(String keyword) onKeyword,
        }) =>
            startWakeKwsSpotter(
          modelDir: modelDir,
          keywordsLine: keywordsLine,
          onWindow: (window) => onWindow(window),
          onKeyword: onKeyword,
        ),
      );
}

/// The gate with the production seams: the embedding runs in a worker isolate
/// and the owner print comes from the stored file.
WakeOwnerGate buildWakeOwnerGate({
  Future<List<double>?> Function(Uint8List pcm16)? embed,
  Future<List<double>?> Function()? loadOwner,
  Future<void> Function(WakeGateDecision decision)? onAccepted,
  Future<void> Function(WakeGateDecision decision)? onRejected,
  void Function(String event, Map<String, Object?> fields)? log,
}) {
  return WakeOwnerGate(
    embed: embed ?? (pcm16) => SherpaVoiceprintSurface().embed(pcm16),
    loadOwner: loadOwner ?? _loadOwnerEmbedding,
    onAccepted: onAccepted,
    onRejected: onRejected,
    log: log,
    readRejectedCount: () => SharedPreferencesUtil().wakeGateRejectedCount,
    writeRejectedCount: (count) => SharedPreferencesUtil().setWakeGateRejectedCount(count),
  );
}

/// The owner's stored embedding, or null when nothing is enrolled.
Future<List<double>?> _loadOwnerEmbedding() async {
  final print = await loadOwnerVoiceprint();
  if (print == null) return null;
  return print.embedding.toList();
}
