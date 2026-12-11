import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/backend/schema/geolocation.dart';
import 'package:omi/gen/phone_mic_pigeon.g.dart';
import 'package:omi/services/phone_mic/phone_mic_location.dart';
import 'package:omi/services/wals/mobile_standard_batch.dart';
import 'package:omi/utils/logger.dart';
import 'package:opus_dart/opus_dart.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

/// LOCAL ADAPT: the phone microphone as a frame pump into the pendant Standard
/// batch lane (local fork only). The native PhoneMic module streams PCM16 mono
/// 16 kHz frames to Dart; every 320-sample group is opus-encoded and journaled
/// by [MobileStandardBatch.route] under `opusFS320` — the same lane the pendant
/// feeds, so the sealed WAL files upload through the existing batch machinery.
/// The removed phone-mic conversation recorder (SCA-4440) is not revived: no
/// live socket, no capture state; audio lands in the batch journal only.
class PhoneBatchMicPump implements PhoneMicFlutterApi {
  PhoneBatchMicPump({
    required this.lane,
    this.onCaptureEnded,
    PhoneMicHostApi? hostApi,
    bool registerFlutterApi = true,
    bool Function()? isAndroidPlatform,
    Future<bool> Function()? microphonePermission,
    Uint8List Function(Int16List samples)? encodeFrame,
    PhoneMicLocation? location,
  })  : _hostApi = hostApi ?? PhoneMicHostApi(),
        _isAndroidPlatform = isAndroidPlatform ?? (() => Platform.isAndroid),
        _microphonePermission = microphonePermission ?? (() async => (await Permission.microphone.request()).isGranted),
        _encodeFrame = encodeFrame,
        _location = location ?? PhoneMicLocation() {
    if (registerFlutterApi) PhoneMicFlutterApi.setUp(this);
  }

  final MobileStandardBatch lane;
  final PhoneMicHostApi _hostApi;
  final bool Function() _isAndroidPlatform;
  final Future<bool> Function() _microphonePermission;

  /// Test seam for the opus encode call; production creates a
  /// [SimpleOpusEncoder] per session.
  final Uint8List Function(Int16List samples)? _encodeFrame;

  /// The lane sealed this recording's file; composition wires this to the
  /// pendant end path (`onMobileBatchCaptureEnded`) so the upload hold releases.
  final void Function(String recordingSessionId)? onCaptureEnded;

  /// Captures the place of each recording (owner decision 2026-12-11). Set as
  /// the open WAL's location so both upload lanes can carry a place.
  final PhoneMicLocation _location;

  static const int _samplesPerFrame = 320; // opusFS320 frame = 640 PCM bytes.
  static const int _frameBytes = _samplesPerFrame * 2;
  SimpleOpusEncoder? _encoder;
  Uint8List _pending = Uint8List(0);
  bool _running = false;
  int _sessionId = 0;
  String? _recordingSessionId;
  Geolocation? _geolocation;

  /// Set the instant the user turns the phone-mic switch off, cleared only when
  /// they turn it on. A start queued behind a still-draining stop (the headset
  /// re-arm `stop(); start();`, a late boot start, or a native re-arm) then
  /// becomes a no-op, so the native recorder cannot be restarted after the user
  /// asked it to stop (real-device defect D-B6-5).
  bool _disabled = false;

  void disable() => _disabled = true;
  void enable() => _disabled = false;

  /// Serializes start()/stop(). The settings switch fires stop() without
  /// awaiting it, so turning it off and straight back on used to run the two
  /// bodies concurrently: the older stop's tail (encoder destroy, recording id
  /// clear) could land after the newer start had set up its session, leaving
  /// `_running` true with nothing routed — frames reached onAudioFrame but
  /// every one was dropped, and no WAL was written until a cold restart. One
  /// chain makes each call run to completion before the next begins, so the
  /// newer start always wins and the older stop can never touch its state.
  Future<void> _lifecycle = Future.value();

  /// Runs [op] after every previously queued lifecycle call. Never errors the
  /// chain: an op's failure goes to its own future, not to later ops.
  Future<T> _serial<T>(Future<T> Function() op) {
    final completer = Completer<T>();
    _lifecycle = _lifecycle.then((_) async {
      try {
        completer.complete(await op());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  /// Encoded frames the lane refused, oldest first, waiting for it to take
  /// frames again. Bounded: past [_maxHeldFrames] the oldest go.
  final List<Uint8List> _held = <Uint8List>[];
  Future<void>? _draining;
  DateTime? _retryDrainAt;

  /// 90 s of audio at 50 frames/s. A lane down longer than that keeps its
  /// newest audio rather than the start of the outage.
  static const int _maxHeldFrames = 90 * 50;

  /// Frames per group between pauses in a drain; the lane refuses VAD work
  /// beyond 32 queued inferences, so a group stays under it.
  static const int _drainPauseFrames = 16;
  static const Duration _drainRetryEvery = Duration(milliseconds: 500);

  /// How long [stop] waits for held frames to journal before sealing anyway.
  static const Duration _stopDrainBudget = Duration(seconds: 3);

  /// The pump the composition root owns (local fork, Android); the settings
  /// toggle reaches it through this holder. Null everywhere else.
  static PhoneBatchMicPump? instance;

  bool get isRunning => _running;
  String? get recordingSessionId => _recordingSessionId;

  /// Test seam: the drain of held frames in flight, for awaiting it.
  @visibleForTesting
  Future<void> get pendingDrain => _draining ?? Future.value();

  /// Splits accumulated PCM16 bytes into whole 320-sample (640-byte) frames
  /// plus the partial remainder to carry into the next arrival. Pure seam.
  static ({List<Uint8List> frames, Uint8List remainder}) splitPcmFrames(List<int> pcm) {
    final frames = <Uint8List>[];
    for (var offset = 0; offset + _frameBytes <= pcm.length; offset += _frameBytes) {
      frames.add(Uint8List.fromList(pcm.sublist(offset, offset + _frameBytes)));
    }
    return (
      frames: frames,
      remainder: Uint8List.fromList(pcm.sublist(frames.length * _frameBytes)),
    );
  }

  /// iOS has no native module for this lane; returns false there and when the
  /// microphone permission or native start fails.
  Future<bool> start() => _serial(() => _start());

  Future<bool> _start() async {
    if (_disabled) return false;
    if (!_isAndroidPlatform() || _running) return _running;
    if (!await _microphonePermission()) {
      Logger.debug('[PhoneBatchMic] microphone permission denied');
      return false;
    }
    // The very first start in a new process can race the flutter-api handler
    // registration: native begins streaming frames as soon as _hostApi.start
    // returns, and a frame that lands before Dart has bound its incoming
    // message handlers is dropped, leaving the pump never knowing it is
    // running (real-device defect D-B6-4 — all first-start frames empty until
    // a cold restart). Letting the current event-loop turn finish lets those
    // handlers settle before the native stream begins.
    await Future<void>.delayed(Duration.zero);
    // Warm the lane (journal, disk check, VAD) before frames can arrive.
    lane.authorize(true, localPreview: false);
    await lane.pendingInitialization;
    _sessionId++;
    final encoder =
        _encodeFrame == null ? SimpleOpusEncoder(sampleRate: 16000, channels: 1, application: Application.audio) : null;
    try {
      await _hostApi.start(PhoneMicCaptureMode.stream, _sessionId, SharedPreferencesUtil().useHeadsetMic);
    } catch (e) {
      encoder?.destroy();
      Logger.error('[PhoneBatchMic] native start failed: $e');
      return false;
    }
    _encoder = encoder;
    _pending = Uint8List(0);
    // A new recording never inherits the last one's held frames.
    _held.clear();
    _retryDrainAt = null;
    _recordingSessionId = const Uuid().v4();
    _running = true;
    // One capture per recording, off the frame path: frames arriving first are
    // journaled without a place, and the buffer stamps the open file when the
    // fix lands (a cached fix resolves at once).
    _geolocation = null;
    final recordingSessionId = _recordingSessionId!;
    unawaited(_location.begin(recordingSessionId).then((geolocation) {
      if (_recordingSessionId == recordingSessionId) _geolocation = geolocation;
    }));
    return true;
  }

  Future<void> stop() => _serial(() => _stop());

  Future<void> _stop() async {
    if (!_running) return;
    _running = false;
    try {
      // Resolves only after native teardown drained: no frames arrive after.
      await _hostApi.stop();
    } catch (e) {
      Logger.error('[PhoneBatchMic] native stop failed: $e');
    }
    _encoder?.destroy();
    _encoder = null;
    _pending = Uint8List(0);
    final recordingSessionId = _recordingSessionId;
    // Frames the lane refused earlier belong to this recording too: journal
    // them before the file seals, bounded so a lane that never comes back
    // cannot hold the stop (or the next start) hostage.
    _retryDrainAt = null;
    try {
      await _drainHeld(force: true).timeout(_stopDrainBudget, onTimeout: () {});
      if (_held.isNotEmpty) await _drainHeld(force: true).timeout(_stopDrainBudget, onTimeout: () {});
    } catch (e) {
      Logger.error('[PhoneBatchMic] held-frame drain failed: $e');
    }
    _held.clear();
    _recordingSessionId = null;
    if (recordingSessionId != null) {
      // The journal seals; the upload hold releases for this recording.
      lane.sealForEnd();
      onCaptureEnded?.call(recordingSessionId);
    }
  }

  // PhoneMicFlutterApi

  @override
  void onAudioFrame(Uint8List pcm16leMono16k, int sessionId) {
    if (sessionId != _sessionId || !_running) return;
    final merged = _pending.isEmpty
        ? pcm16leMono16k
        : (Uint8List(_pending.length + pcm16leMono16k.length)
          ..setAll(0, _pending)
          ..setAll(_pending.length, pcm16leMono16k));
    final split = splitPcmFrames(merged);
    _pending = split.remainder;
    for (final frame in split.frames) {
      _routeFrame(frame);
    }
  }

  @override
  void onStateChanged(PhoneMicCaptureState state, int sessionId) {
    if (sessionId != _sessionId || !_running) return;
    if (state == PhoneMicCaptureState.idle) {
      // Native stopped itself (fatal native failure): drain, seal, teardown.
      unawaited(stop());
      return;
    }
    Logger.debug('[PhoneBatchMic] state $state');
  }

  @override
  void onCaptureError(String code, String message, int sessionId) {
    if (sessionId != _sessionId) return;
    // The native module self-heals (converter rebuild, media-services reset);
    // a terminal failure arrives as the idle state above.
    Logger.error('[PhoneBatchMic] capture error $code: $message');
  }

  @override
  void onBatchProgress(double capturedSeconds, int sessionId) {
    Logger.debug('[PhoneBatchMic] unexpected batch progress $capturedSeconds');
  }

  void _routeFrame(Uint8List frame) {
    final recordingSessionId = _recordingSessionId;
    if (recordingSessionId == null) return;
    final samples = Int16List.view(frame.buffer, frame.offsetInBytes, _samplesPerFrame);
    final encoded = _encodeFrame != null ? _encodeFrame!(samples) : _encoder!.encode(input: samples);
    if (_held.isNotEmpty) {
      // Behind a drain: queue, so older held frames journal before this one.
      _hold(encoded);
      unawaited(_drainHeld());
      return;
    }
    if (!_journal(encoded, recordingSessionId)) {
      // Refused while warming up, after the 2-minute lease expiry, or on a
      // transient VAD failure (the queue overflows whenever this isolate
      // stalls and frames then arrive in a burst). Re-assert the standing
      // local-fork authorization so the lane becomes ready again, and keep
      // the frame until it does: this pump has no live socket to hand
      // refused audio to, so dropping it loses speech.
      _hold(encoded);
      _requestLane();
      unawaited(_drainHeld());
    }
  }

  bool _journal(Uint8List encoded, String recordingSessionId) => lane.route(encoded,
      codec: BleAudioCodec.opusFS320,
      realtimeConsumer: false,
      recordingSessionId: recordingSessionId,
      geolocation: _geolocation);

  /// Re-asserts the standing local-fork authorization: a warming, expired,
  /// or failed lane initializes again.
  void _requestLane() => lane.authorize(true, localPreview: false);

  void _hold(Uint8List encoded) {
    _held.add(encoded);
    final overflow = _held.length - _maxHeldFrames;
    if (overflow > 0) _held.removeRange(0, overflow);
  }

  /// Journals held frames in order, in small groups with a pause between
  /// them so the lane's bounded VAD queue never overflows and flips it back
  /// to warming up. A lane that still refuses after a fresh warm-up is left
  /// alone until [_drainRetryEvery] has passed — the next refused frame or
  /// [stop] tries again. Never throws.
  Future<void> _drainHeld({bool force = false}) {
    final running = _draining;
    if (running != null) return force ? running : Future.value();
    if (_held.isEmpty) return Future.value();
    if (!force && _retryDrainAt != null && DateTime.now().isBefore(_retryDrainAt!)) return Future.value();
    return _draining = _drain().whenComplete(() => _draining = null);
  }

  Future<void> _drain() async {
    try {
      await lane.pendingInitialization;
      var sincePause = 0;
      while (_held.isNotEmpty) {
        final recordingSessionId = _recordingSessionId;
        if (recordingSessionId == null) return;
        if (!_journal(_held.first, recordingSessionId)) {
          _requestLane();
          await lane.pendingInitialization;
          if (!_journal(_held.first, recordingSessionId)) {
            _retryDrainAt = DateTime.now().add(_drainRetryEvery);
            Logger.debug('[PhoneBatchMic] lane refused ${_held.length} held frames; retrying in $_drainRetryEvery');
            return;
          }
        }
        _held.removeAt(0);
        if (++sincePause >= _drainPauseFrames) {
          sincePause = 0;
          await lane.pendingInference;
        }
      }
    } catch (e) {
      Logger.error('[PhoneBatchMic] held-frame drain failed: $e');
    }
  }
}
