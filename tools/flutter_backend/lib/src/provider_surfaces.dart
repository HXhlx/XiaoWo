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
