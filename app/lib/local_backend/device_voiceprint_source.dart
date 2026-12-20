import 'dart:typed_data';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/services/services.dart';
import 'package:omi/utils/enums.dart';
import 'package:opus_dart/opus_dart.dart';
import 'package:permission_handler/permission_handler.dart';

/// Any failure the enrolment's controller renders as "recording failed".
const String _recordingFailed = 'recording_failed';

/// Reads the 小蜗's own audio out of the capture's device-audio tap and
/// decodes it into the 16 kHz mono PCM16 the enrolment records.
class DeviceVoiceprintSource {
  DeviceVoiceprintSource({
    required this.addListener,
    required this.removeListener,
    required this.codec,
  });

  /// Subscribes to the capture's device audio.
  final void Function(void Function(List<int> packet) listener) addListener;

  /// Unsubscribes from the capture's device audio.
  final void Function(void Function(List<int> packet) listener) removeListener;

  /// The codec the capture is streaming.
  final BleAudioCodec Function() codec;

  SimpleOpusDecoder? _opus;
  void Function(List<int> packet)? _listener;

  /// True while the source is recording.
  bool get recording => _listener != null;

  /// Starts recording. [onPcm] receives 16 kHz mono PCM16.
  Future<void> start(void Function(Uint8List pcm) onPcm) async {
    stop();
    void onPacket(List<int> packet) {
      final pcm = _pcm(packet);
      if (pcm != null) onPcm(pcm);
    }

    _listener = onPacket;
    addListener(onPacket);
  }

  /// Stops recording and frees the decoder.
  void stop() {
    final listener = _listener;
    if (listener != null) removeListener(listener);
    _listener = null;
    _opus?.destroy();
    _opus = null;
  }

  /// The PCM inside one 小蜗 packet: the three-byte transport header comes
  /// off, then opus is decoded (pcm16 pendants send it raw). Null for codecs
  /// the voiceprint model cannot take.
  Uint8List? _pcm(List<int> packet) {
    if (packet.length <= 3) return null;
    final payload = Uint8List.fromList(packet.sublist(3));
    final current = codec();
    if (current == BleAudioCodec.pcm16) return payload;
    if (!current.isOpusSupported()) return null;
    try {
      final samples = (_opus ??= SimpleOpusDecoder(sampleRate: 16000, channels: 1)).decode(input: payload);
      if (samples.isEmpty) return null;
      final bytes = Uint8List(samples.length * 2);
      final view = ByteData.view(bytes.buffer);
      for (var i = 0; i < samples.length; i++) {
        view.setInt16(i * 2, samples[i], Endian.little);
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }
}

/// The audio source of the owner-voiceprint enrolment.
///
/// The enrolment records from a microphone that is really producing sound: the
/// 小蜗 while the capture is pulling its audio, the phone's own microphone
/// while it is not. A source that only exists on paper — a capture provider in
/// scope, a wearable that is paired but silent — records nothing.
///
/// The source owns the choice, the permission check and the recorder's
/// lifetime. It asks for no permission and opens no recorder when it is
/// built. The first take that starts locks the choice: the three sentences
/// come from one microphone, and a wearable that drops ends the take instead
/// of moving to the phone.
class OwnerVoiceprintSource {
  OwnerVoiceprintSource(
    CaptureProvider? capture, {
    IMicRecorderService Function()? micFactory,
    Future<bool> Function()? micPermission,
  })  : _capture = capture,
        _micFactory = micFactory ?? _newMic,
        _micPermission = micPermission;

  /// The microphone permission was refused. Nothing starts.
  static const String errorPermissionDenied = 'permission_denied';

  /// Another recording holds the microphone. Nothing starts, and the other
  /// recording is left alone.
  static const String errorMicBusy = 'mic_busy';

  final CaptureProvider? _capture;
  final IMicRecorderService Function() _micFactory;
  final Future<bool> Function()? _micPermission;

  DeviceVoiceprintSource? _device;
  IMicRecorderService? _mic;

  /// The source this enrolment is bound to; null until the first take starts.
  bool? _lockedToDevice;

  /// Bumped by every stop: a callback from an older take is dropped.
  int _generation = 0;

  /// True while the enrolment records through the 小蜗 rather than the phone.
  bool get usesDevice => _lockedToDevice ?? _deviceStreaming(_capture);

  /// Starts one take. [onPcm] receives 16 kHz mono PCM16.
  ///
  /// Throws [StateError] when the take cannot start: a refused microphone
  /// permission, a microphone another recording holds, or any other failure.
  /// A start that is cancelled while it waits opens nothing.
  Future<void> start(void Function(Uint8List pcm) onPcm) async {
    final generation = ++_generation;
    if (_lockedToDevice ?? _deviceStreaming(_capture)) {
      await _startDevice(generation, onPcm);
      return;
    }
    await _startPhone(generation, onPcm);
  }

  /// Stops the take and releases what it opened. Safe at any time, more than
  /// once, and while [start] is still waiting.
  void stop() {
    _generation++;
    _device?.stop();
    _device = null;
    _mic?.stop();
    _mic = null;
  }

  Future<void> _startDevice(int generation, void Function(Uint8List) onPcm) async {
    final capture = _capture;
    if (capture == null || !_deviceStreaming(capture)) {
      // Bound to the 小蜗 and its stream is gone: the phone does not take its
      // place.
      throw StateError(_recordingFailed);
    }
    final source = DeviceVoiceprintSource(
      addListener: capture.addDeviceAudioListener,
      removeListener: capture.removeDeviceAudioListener,
      codec: () => capture.pendantTapCodec,
    );
    _device = source;
    await source.start((pcm) => _deliver(generation, pcm, onPcm));
    if (generation != _generation) {
      source.stop();
      if (identical(_device, source)) _device = null;
      return;
    }
    _lockedToDevice = true;
  }

  Future<void> _startPhone(int generation, void Function(Uint8List) onPcm) async {
    if (_phoneMicHeld(_capture)) throw StateError(errorMicBusy);
    final granted = await _askForMicrophone();
    if (generation != _generation) return;
    if (!granted) throw StateError(errorPermissionDenied);
    // The permission dialog can take a while, and another recording may have
    // taken the microphone in the meantime.
    if (_phoneMicHeld(_capture)) throw StateError(errorMicBusy);
    final mic = _micFactory();
    try {
      await mic.start(onByteReceived: (bytes) => _deliver(generation, bytes, onPcm));
    } catch (_) {
      if (generation != _generation) return;
      throw StateError(_recordingFailed);
    }
    if (generation != _generation) {
      // The take was cancelled while the recorder was coming up.
      mic.stop();
      return;
    }
    _mic = mic;
    _lockedToDevice = false;
  }

  /// Hands one chunk of PCM to the take it belongs to.
  void _deliver(int generation, Uint8List pcm, void Function(Uint8List) onPcm) {
    if (generation != _generation) return;
    onPcm(pcm);
  }

  /// The runtime microphone permission: granted, or asked for once.
  Future<bool> _askForMicrophone() async {
    final check = _micPermission;
    if (check != null) {
      try {
        return await check();
      } catch (_) {
        return false;
      }
    }
    try {
      if (await Permission.microphone.isGranted) return true;
      final status = await Permission.microphone.request();
      return status.isGranted;
    } catch (_) {
      // A permission that cannot be read is not a permission: nothing starts.
      return false;
    }
  }

  /// The 小蜗 counts as streaming only while the capture is really pulling
  /// its audio: a paired wearable that is silent, muted or out of repair is
  /// not a microphone.
  static bool _deviceStreaming(CaptureProvider? capture) {
    if (capture == null) return false;
    return capture.recordingState == RecordingState.deviceRecord &&
        !capture.isPaused &&
        !capture.pendantCaptureActionRequired;
  }

  /// Another recording holds the phone's microphone.
  static bool _phoneMicHeld(CaptureProvider? capture) {
    if (capture == null) return false;
    return switch (capture.recordingState) {
      RecordingState.record || RecordingState.systemAudioRecord || RecordingState.interrupted => true,
      _ => false,
    };
  }

  /// The recorder of one take: this app's own foreground microphone. The
  /// capture's shared background recorder is left alone, because taking it
  /// would interrupt whatever the app is recording.
  static IMicRecorderService _newMic() => MicRecorderService();
}
