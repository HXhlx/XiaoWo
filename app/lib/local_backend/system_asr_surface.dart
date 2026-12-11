import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'package:flutter_backend/embedded.dart';
import 'package:omi/utils/audio/wav_bytes.dart';

/// `local-asr-system` card, served by the phone's system speech recognizer
/// through MethodChannel `com.omi/system_asr` (Android SpeechRecognizer; on
/// MIUI the recognition service is the 小爱 voice engine). No model to
/// download: a host without a recognizer (unregistered channel, below-API-33
/// device, no recognition service) makes this throw, and the provider chain
/// falls to the next asr card.
class SystemAsrSurface implements SttSurface {
  SystemAsrSurface({this.channel = const MethodChannel('com.omi/system_asr')});

  /// Injectable so tests mock the channel without a device.
  final MethodChannel channel;

  /// Whether this host can recognize at all: the native plugin registered its
  /// channel and reports Android 13+ with a recognition service. False on any
  /// other platform or a missing channel, so the caller can skip the card.
  Future<bool> available() async {
    try {
      return await channel.invokeMethod<bool>('available') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<SttResult> transcribePcm(Uint8List pcm16, {int sampleRate = 16000, int channels = 1, String? language}) {
    final wav = WavBytes.fromPcm(pcm16, sampleRate: sampleRate, numChannels: channels).asBytes();
    return _transcribe(wav, language);
  }

  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) {
    // The body is a client-authored multipart form; pull the `file` part out
    // and feed its bytes to the recognizer (WAV header kept; bare PCM also
    // accepted natively). The multipart helper is copied from
    // on_device_surfaces.dart rather than shared across files.
    final audio = _extractMultipartFile(body, contentType);
    return _transcribe(audio, null);
  }

  Future<SttResult> _transcribe(Uint8List wav, String? language) async {
    final Map<Object?, Object?>? reply;
    try {
      reply = await channel.invokeMapMethod<Object?, Object?>('recognize', {
        'wav': wav,
        if (language != null && language.isNotEmpty) 'language': language,
      });
    } on PlatformException catch (e) {
      throw SttException('system recognizer channel failed: ${e.code}');
    } on MissingPluginException {
      // No native registration (desktop test host): the card cannot serve.
      throw SttException('system recognizer unavailable on this host');
    }
    if (reply == null) {
      throw SttException('system recognizer gave no reply');
    }
    if (reply['ok'] != true) {
      throw SttException('system recognizer unavailable: ${reply['reason'] ?? 'unknown'}');
    }
    final text = ((reply['text'] as String?) ?? '').trim();
    return SttResult(
      text: text,
      segments: text.isEmpty ? const [] : [SttSegment(text: text, start: 0, end: _durationSeconds(wav))],
    );
  }

  /// Whole-audio duration from a canonical 44-byte RIFF header (channels from
  /// the fmt chunk), mono fallback for bare PCM. The recognizer returns no
  /// word timings, so one segment covers the whole clip.
  double _durationSeconds(Uint8List wav) {
    if (wav.length >= 44 && _isRiff(wav)) {
      final bd = ByteData.sublistView(wav);
      final channels = bd.getUint16(22, Endian.little);
      final rate = bd.getUint32(24, Endian.little);
      final data = bd.getUint32(40, Endian.little);
      if (rate > 0 && data > 0) return data / (2 * (channels > 0 ? channels : 1) * rate);
    }
    return wav.length / 2 / 16000;
  }

  bool _isRiff(Uint8List wav) =>
      wav[0] == 0x52 &&
      wav[1] == 0x49 &&
      wav[2] == 0x46 &&
      wav[3] == 0x46 &&
      wav[8] == 0x57 &&
      wav[9] == 0x41 &&
      wav[10] == 0x56 &&
      wav[11] == 0x45;
}

/// Pulls the first file part's bytes out of a multipart/form body. A raw
/// (non-multipart) body is returned unchanged. Copied from
/// on_device_surfaces.dart to avoid a cross-file refactor of that private
/// helper.
Uint8List _extractMultipartFile(Uint8List body, String contentType) {
  final boundary = RegExp('boundary="?([^";]+)"?').firstMatch(contentType)?.group(1);
  if (boundary == null) return body;
  final delim = Uint8List.fromList('--$boundary'.codeUnits);
  final first = _indexOfBytes(body, delim, 0);
  if (first < 0) return body;
  // Part headers end at the first blank line after the delimiter.
  final headersEnd = _indexOfBytes(body, Uint8List.fromList([13, 10, 13, 10]), first);
  int dataStart;
  if (headersEnd < 0) {
    // Malformed: no header block — treat everything after the delimiter line.
    dataStart = _indexOfBytes(body, Uint8List.fromList([13, 10]), first) + 2;
  } else {
    dataStart = headersEnd + 4;
  }
  // Data ends at the closing delimiter, minus the part's trailing CRLF.
  final close = _indexOfBytes(body, delim, dataStart);
  final dataEnd = close < 0 ? body.length : close - 2;
  return Uint8List.sublistView(body, dataStart, dataEnd > dataStart ? dataEnd : dataStart);
}

int _indexOfBytes(Uint8List haystack, Uint8List needle, int from) {
  if (needle.isEmpty) return from;
  for (var i = from; i <= haystack.length - needle.length; i++) {
    var matched = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        matched = false;
        break;
      }
    }
    if (matched) return i;
  }
  return -1;
}
