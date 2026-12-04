import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/gen/phone_mic_pigeon.g.dart';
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
  })  : _hostApi = hostApi ?? PhoneMicHostApi(),
        _isAndroidPlatform = isAndroidPlatform ?? (() => Platform.isAndroid),
        _microphonePermission = microphonePermission ?? (() async => (await Permission.microphone.request()).isGranted),
        _encodeFrame = encodeFrame {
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

  static const int _samplesPerFrame = 320; // opusFS320 frame = 640 PCM bytes.
  static const int _frameBytes = _samplesPerFrame * 2;
  SimpleOpusEncoder? _encoder;
  Uint8List _pending = Uint8List(0);
  bool _running = false;
  int _sessionId = 0;
  String? _recordingSessionId;

  /// The pump the composition root owns (local fork, Android); the settings
  /// toggle reaches it through this holder. Null everywhere else.
  static PhoneBatchMicPump? instance;

  bool get isRunning => _running;
  String? get recordingSessionId => _recordingSessionId;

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
  Future<bool> start() async {
    if (!_isAndroidPlatform() || _running) return _running;
    if (!await _microphonePermission()) {
      Logger.debug('[PhoneBatchMic] microphone permission denied');
      return false;
    }
    // Warm the lane (journal, disk check, VAD) before frames can arrive.
    lane.authorize(true, localPreview: false);
    await lane.pendingInitialization;
    _sessionId++;
    final encoder =
        _encodeFrame == null ? SimpleOpusEncoder(sampleRate: 16000, channels: 1, application: Application.audio) : null;
    try {
      await _hostApi.start(PhoneMicCaptureMode.stream, _sessionId);
    } catch (e) {
      encoder?.destroy();
      Logger.error('[PhoneBatchMic] native start failed: $e');
      return false;
    }
    _encoder = encoder;
    _pending = Uint8List(0);
    _recordingSessionId = const Uuid().v4();
    _running = true;
    return true;
  }

  Future<void> stop() async {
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
    if (!lane.route(encoded,
        codec: BleAudioCodec.opusFS320, realtimeConsumer: false, recordingSessionId: recordingSessionId)) {
      // Refused while warming up, after the 2-minute lease expiry, or on a
      // transient VAD failure: re-assert the standing local-fork authorization
      // so the next frame can journal. shortcut: the refused frame itself is
      // lost — this pump has no live-socket fallback to hand it to.
      lane.authorize(true, localPreview: false);
    }
  }
}
