import 'dart:typed_data';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:opus_dart/opus_dart.dart';

/// Records the owner's voice through the 小蜗.
///
/// The enrolment and the wake window have to come from the same microphone.
/// A print taken from the phone's own microphone and a window taken from the
/// 小蜗's are two different channels, and the cosine similarity between them
/// says more about the microphones than about the owner — so the local build
/// records through the device the wake word is heard on.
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
