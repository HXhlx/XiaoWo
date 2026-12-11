import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'provider_surfaces.dart';

const kDefaultSttUpstream = 'http://127.0.0.1:8200';

/// Which wire shape a cloud card's transcription endpoint speaks.
///
/// [local] is the adjacent STT worker's `POST <base>/v1/transcribe`
/// (`{text, segments, detected_language}`). [openAi] is the OpenAI-compatible
/// transcription API that siliconflow and custom cards expose:
/// `POST <base>/audio/transcriptions` — multipart `file` + `model`, Bearer
/// auth, `{"text": ...}` reply (R-07).
enum SttEndpointStyle { local, openAi }

/// Result shape the local STT worker (`omi_stt_server.py` / `omi_funasr_server.py`)
/// returns from `POST /v1/transcribe`:
/// `{text, segments:[{start,end,text,speaker}], detected_language}`.
class SttResult {
  SttResult({required this.text, required this.segments, this.language});

  factory SttResult.fromJson(Map<String, dynamic> j) => SttResult(
    text: j['text'] as String? ?? '',
    segments: (j['segments'] as List?)?.map((e) => SttSegment.fromJson(e as Map<String, dynamic>)).toList() ?? const [],
    language: j['detected_language'] as String?,
  );

  final String text;
  final List<SttSegment> segments;
  final String? language;
}

class SttSegment {
  SttSegment({required this.text, required this.start, required this.end, this.speaker});

  factory SttSegment.fromJson(Map<String, dynamic> j) => SttSegment(
    text: j['text'] as String? ?? '',
    start: (j['start'] as num?)?.toDouble() ?? 0,
    end: (j['end'] as num?)?.toDouble() ?? 0,
    speaker: j['speaker'] as String?,
  );

  final String text;
  final double start;
  final double end;
  final String? speaker;

  Map<String, dynamic> toJson() => {'text': text, 'start': start, 'end': end, if (speaker != null) 'speaker': speaker};
}

/// Transcribes audio through an adjacent local STT worker. The worker accepts
/// multipart `file=`, so this client encodes any audio buffer as a WAV part.
class SttClient implements SttSurface {
  SttClient({
    http.Client? client,
    this.upstream = kDefaultSttUpstream,
    this.style = SttEndpointStyle.local,
    this.apiKey,
    this.model = '',
  }) : _client = client ?? http.Client();

  final http.Client _client;
  final String upstream;

  /// [SttEndpointStyle.local] posts to `$upstream/v1/transcribe`;
  /// [SttEndpointStyle.openAi] posts to `$upstream/audio/transcriptions`.
  final SttEndpointStyle style;

  /// Bearer token for the [SttEndpointStyle.openAi] cloud cards; unused by the
  /// key-free local worker.
  final String? apiKey;

  /// Cloud model id for the multipart `model` field. Empty on local cards,
  /// whose worker picks its own engine.
  final String model;

  Future<SttResult> transcribe(Uint8List audio, {String? language, String filename = 'audio.wav'}) async {
    if (style == SttEndpointStyle.openAi) {
      final request = http.MultipartRequest('POST', Uri.parse('$upstream/audio/transcriptions'))
        ..files.add(http.MultipartFile.fromBytes('file', audio, filename: filename));
      if (model.isNotEmpty) request.fields['model'] = model;
      if (language != null) request.fields['language'] = language;
      if (apiKey != null && apiKey!.isNotEmpty) {
        request.headers['Authorization'] = 'Bearer $apiKey';
      }
      final streamed = await _client.send(request);
      final body = await streamed.stream.bytesToString();
      if (streamed.statusCode != 200) {
        throw SttException('upstream ${streamed.statusCode}: $body');
      }
      // OpenAI transcription replies `{"text": ...}`; any other fields are
      // ignored.
      final json = jsonDecode(body) as Map<String, dynamic>;
      final text = json['text'] as String? ?? '';
      return SttResult(
        text: text,
        segments: text.isEmpty ? const [] : [SttSegment(text: text, start: 0, end: 0)],
      );
    }
    final request = http.MultipartRequest('POST', Uri.parse('$upstream/v1/transcribe'))
      ..files.add(http.MultipartFile.fromBytes('file', audio, filename: filename));
    if (language != null) request.fields['language'] = language;
    final streamed = await _client.send(request);
    final body = await streamed.stream.bytesToString();
    if (streamed.statusCode != 200) {
      throw SttException('upstream ${streamed.statusCode}: $body');
    }
    return SttResult.fromJson(jsonDecode(body) as Map<String, dynamic>);
  }

  /// Wraps a PCM16 buffer into a minimal RIFF/WAV container so worker decoders
  /// that sniff by suffix see a valid file.
  @override
  Future<SttResult> transcribePcm(Uint8List pcm16, {int sampleRate = 16000, int channels = 1, String? language}) =>
      transcribe(
        wrapWav(pcm16, sampleRate: sampleRate, channels: channels),
        language: language,
        filename: 'audio.wav',
      );

  /// Forward a client-authored multipart body unchanged (mobile uploads a
  /// `file=` part the worker already understands). For the OpenAI style the
  /// body must be rebuilt: the cloud endpoint wants its own `model` field and
  /// Bearer auth, so the uploaded file part is re-sent through [transcribe].
  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) async {
    if (style == SttEndpointStyle.openAi) {
      final audio = _firstFilePart(body, contentType);
      if (audio == null) throw SttException('multipart body has no file part');
      return transcribe(audio, filename: 'audio.wav');
    }
    final res = await _client.post(
      Uri.parse('$upstream/v1/transcribe'),
      headers: {'content-type': contentType},
      body: body,
    );
    if (res.statusCode != 200) {
      throw SttException('upstream ${res.statusCode}: ${res.body}');
    }
    return SttResult.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  void close() => _client.close();

  /// 44-byte canonical RIFF header + PCM16 LE payload.
  static Uint8List wrapWav(Uint8List pcm, {int sampleRate = 16000, int channels = 1}) {
    final byteRate = sampleRate * channels * 2;
    final dataSize = pcm.length;
    final header = Uint8List(44);
    void putString(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        header[offset + i] = s.codeUnitAt(i);
      }
    }

    void putU32(int offset, int v) => header.buffer.asByteData().setUint32(offset, v, Endian.little);
    void putU16(int offset, int v) => header.buffer.asByteData().setUint16(offset, v, Endian.little);

    putString(0, 'RIFF');
    putU32(4, 36 + dataSize);
    putString(8, 'WAVE');
    putString(12, 'fmt ');
    putU32(16, 16);
    putU16(20, 1); // PCM
    putU16(22, channels);
    putU32(24, sampleRate);
    putU32(28, byteRate);
    putU16(32, channels * 2);
    putU16(34, 16);
    putString(36, 'data');
    putU32(40, dataSize);
    final out = Uint8List(44 + dataSize)
      ..setRange(0, 44, header)
      ..setRange(44, 44 + dataSize, pcm);
    return out;
  }
}

class SttException implements Exception {
  SttException(this.message);
  final String message;
  @override
  String toString() => 'SttException: $message';
}

/// First `file` (or any named) part's bytes from a client-authored multipart
/// body. Null when the body is not multipart or has no file part. Mirrors the
/// app's extraction; kept here so the backend has no app dependency.
Uint8List? _firstFilePart(Uint8List body, String contentType) {
  final boundary = RegExp('boundary="?([^";]+)"?').firstMatch(contentType)?.group(1);
  if (boundary == null) return null;
  final delim = Uint8List.fromList('--$boundary'.codeUnits);
  final first = _indexOf(body, delim, 0);
  if (first < 0) return null;
  final headerEnd = _indexOf(body, Uint8List.fromList(const [13, 10, 13, 10]), first);
  if (headerEnd < 0) return null;
  final dataStart = headerEnd + 4;
  final close = _indexOf(body, delim, dataStart);
  var dataEnd = close < 0 ? body.length : close;
  // The CRLF before the next delimiter is framing, not data.
  if (dataEnd >= 2 && body[dataEnd - 2] == 13 && body[dataEnd - 1] == 10) dataEnd -= 2;
  if (dataEnd <= dataStart) return null;
  return Uint8List.sublistView(body, dataStart, dataEnd);
}

int _indexOf(Uint8List haystack, Uint8List needle, int from) {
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
