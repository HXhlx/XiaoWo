/// Minimal surfaces the provider router and its consumers share.
///
/// Kept separate from `provider_router.dart` so the concrete clients can
/// implement them without importing the router (avoids an import cycle).
library;

import 'dart:typed_data';

import 'llm_client.dart';
import 'stt_client.dart';
import 'tts.dart';

abstract class LlmSurface {
  Future<LlmReply> complete(List<Map<String, String>> messages, {String? model, double? temperature});
  Stream<String> stream(List<Map<String, String>> messages, {String? model, double? temperature});
}

abstract class SttSurface {
  Future<SttResult> transcribePcm(Uint8List pcm16, {int sampleRate, int channels, String? language});
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType);
}

/// Sink for the per-hop records of one STT chain walk (M8b).
typedef SttCallLog = void Function(SttCallRecord);

/// A surface that knows the parameters its engine actually ran with, for the
/// `[stt-call]` record. Separate from [SttSurface] so no implementer changes.
abstract class SttEngineParams {
  /// Fixed `key` → `value` pairs (no transcript text): SenseVoice reports the
  /// language hint it ignores (auto-detect) and `use_itn`.
  Map<String, String> get engineParams;
}

/// One recognizer hop of the STT chain, recorded so the phone's transcripts can
/// be diagnosed file by file (D-B10-2, M8b). Fixed shape, and it never carries
/// transcript text or keys: [chars] and the clip length say what happened
/// without exposing what was said.
class SttCallRecord {
  const SttCallRecord({
    required this.engine,
    required this.seconds,
    required this.ms,
    required this.result,
    this.chars = 0,
    this.file,
    this.route = 'cloud',
    this.errorType,
    this.errorMessage,
    this.engineParams,
  });

  /// Channel id from the provider catalog (`local-sensevoice`, `local-whisper`, …).
  final String engine;

  /// Decoded clip length in whole seconds (16 kHz mono PCM16 ⇒ 32 000 B/s).
  final int seconds;

  /// Wall time the hop took, milliseconds.
  final int ms;

  /// `text` (words came back), `empty` (a reply with no words) or `error`.
  final String result;

  /// Runes of transcript text; 0 for `empty`/`error`. Never the text itself.
  final int chars;

  /// WAL filename this hop ran for, filled in by the caller that owns the file.
  final String? file;

  /// Which transcription route: `cloud` (小蜗云端 upload) or `phone` (此手机).
  final String route;

  final String? errorType;

  /// First 200 characters of the thrown message.
  final String? errorMessage;

  /// Parameters the engine actually used (SenseVoice: `language`, `use_itn`).
  final Map<String, String>? engineParams;

  SttCallRecord withFile(String filename) => SttCallRecord(
    engine: engine,
    seconds: seconds,
    ms: ms,
    result: result,
    chars: chars,
    file: filename,
    route: route,
    errorType: errorType,
    errorMessage: errorMessage,
    engineParams: engineParams,
  );

  Map<String, Object?> toJson() => {
    'file': file ?? '-',
    'route': route,
    'engine': engine,
    'seconds': seconds,
    'ms': ms,
    'result': result,
    'chars': chars,
    if (errorType != null) 'error_type': errorType,
    if (errorMessage != null) 'error_message': errorMessage,
    ...?engineParams,
  };

  /// `[stt-call] key=value …` — the one line B12 greps in logcat. Values are
  /// whitespace-folded so a fixed-shape line stays parseable.
  String toLogLine() => '[stt-call] ${toJson().entries.map((e) => '${e.key}=${_sttToken(e.value)}').join(' ')}';
}

String _sttToken(Object? value) {
  final text = '${value ?? ''}'.replaceAll(RegExp(r'\s+'), '_');
  return text.isEmpty ? '-' : text;
}

abstract class TtsSurface {
  Future<Uint8List> synthesize(TtsRequest req);
}

/// On-device sentence embedding: texts in, one vector per text out. The
/// vector dimension is the engine's (768 for bge-base-zh, 512 for small,
/// 1024 for Qwen3-Embedding); consumers compute cosine similarity directly.
abstract class EmbedSurface {
  Future<List<List<double>>> embed(List<String> texts);
}

/// One speaker-labelled time span from diarization. Times are seconds from
/// the start of the analysed audio; [speaker] is a cluster index (0, 1, ...),
/// not an identity.
class DiarSpan {
  const DiarSpan({required this.start, required this.end, required this.speaker});

  final double start;
  final double end;
  final int speaker;
}

/// Offline speaker diarization over a complete capture (PCM16, mono). The
/// `local-diar` card serves this in-process; callers own the audio and only
/// ask for spans — nothing is persisted here.
abstract class DiarSurface {
  Future<List<DiarSpan>> diarize(Uint8List pcm16, {int sampleRate = 16000});
}

/// Speaker voiceprint extraction over one PCM16 mono slice: the same sherpa
/// campplus model the diarizer already bundles. Only the vector leaves this
/// surface; the audio stays with the caller (and on the device). Null means the
/// slice had no usable speech.
abstract class VoiceprintSurface {
  Future<List<double>?> embed(Uint8List pcm16, {int sampleRate = 16000});
}

/// Streaming speech denoiser for the `local-denoise` card. One session per
/// live capture; [create] is synchronous so a stream batch stays synchronous
/// up to its transcription call — an async gap there let end-of-capture
/// cleanup run before a late batch had stored its audio.
abstract class DenoiseSurface {
  DenoiseSession create();
}

/// Stateful denoiser for one capture. Chunks go in and out in order.
abstract class DenoiseSession {
  /// Denoises one PCM16 mono chunk. On any failure it returns [pcm16]
  /// unchanged — denoising is an enhancement, never a gate.
  Uint8List process(Uint8List pcm16, {int sampleRate = 16000});

  void free();
}
