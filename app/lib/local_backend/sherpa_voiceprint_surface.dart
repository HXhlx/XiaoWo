import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_backend/embedded.dart';
import 'package:omi/local_backend/audio_convert.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Per-person speaker voiceprint extraction for the naming feature, backed by
/// the same 3D-Speaker CAM++ embedding model the `local-diar` card already
/// ships (`diar/embedding.onnx`). Given one PCM16 slice spoken by a single
/// voice, it returns that voice's embedding (the vector cosine-compared against
/// stored per-person prints). Runs in a worker isolate; the engine is created
/// per call. Returns null when the slice has no usable speech.
class SherpaVoiceprintSurface implements VoiceprintSurface {
  SherpaVoiceprintSurface({this.numThreads = 1});

  final int numThreads;

  @override
  Future<List<double>?> embed(Uint8List pcm16, {int sampleRate = 16000}) async {
    if (pcm16.isEmpty) return null;
    if (!await isOnDeviceModelDownloaded('local-diar')) {
      // No model ⇒ no print; the caller persists the name without one.
      return null;
    }
    final model = '${await modelsRoot()}/diar/embedding.onnx';
    final vector = await Isolate.run(
      () => _embed(model: model, pcm16: pcm16, sampleRate: sampleRate, numThreads: numThreads),
    );
    return vector.isEmpty ? null : vector;
  }

  static List<double> _embed({
    required String model,
    required Uint8List pcm16,
    required int sampleRate,
    required int numThreads,
  }) {
    sherpa.initBindings();
    final extractor = sherpa.SpeakerEmbeddingExtractor(
      config: sherpa.SpeakerEmbeddingExtractorConfig(model: model, numThreads: numThreads, debug: false),
    );
    try {
      var samples = pcm16ToFloats(pcm16);
      // The CAM++ model trains at 16 kHz; resample anything else so its
      // embedding stays comparable to the stored prints.
      if (sampleRate != 16000) {
        samples = resampleLinear(samples, sampleRate, 16000);
      }
      final stream = extractor.createStream();
      try {
        stream.acceptWaveform(samples: samples, sampleRate: 16000);
        if (!extractor.isReady(stream)) return const [];
        return extractor.compute(stream);
      } finally {
        stream.free();
      }
    } finally {
      extractor.free();
    }
  }
}
