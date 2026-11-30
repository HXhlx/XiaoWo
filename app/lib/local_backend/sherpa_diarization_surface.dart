import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_backend/embedded.dart';
import 'package:omi/local_backend/audio_convert.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// `local-diar` card: offline speaker diarization through sherpa-onnx
/// (pyannote segmentation + 3D-Speaker CAM++ embedding — two small models),
/// in-process. One call covers a whole capture.
///
/// The run is a long synchronous FFI call over minutes of audio, so it
/// happens in a worker isolate and the engine is created per call. Memory is
/// the constraint (R6): the backend caps a kept capture at 30 minutes, which
/// is ~57MB of PCM16 sent in and ~115MB of Float32 inside the worker.
class SherpaDiarizationSurface implements DiarSurface {
  SherpaDiarizationSurface({this.numThreads = 2});

  final int numThreads;

  @override
  Future<List<DiarSpan>> diarize(Uint8List pcm16, {int sampleRate = 16000}) async {
    if (!await isOnDeviceModelDownloaded('local-diar')) {
      throw StateError('diarization model not downloaded (请在供应商卡片里下载说话人分离模型)');
    }
    final dir = '${await modelsRoot()}/diar';
    final spans = await Isolate.run(() => _diarize(
          segmentation: '$dir/segmentation.onnx',
          embedding: '$dir/embedding.onnx',
          pcm16: pcm16,
          sampleRate: sampleRate,
          numThreads: numThreads,
        ));
    return [for (final s in spans) DiarSpan(start: s.$1, end: s.$2, speaker: s.$3)];
  }

  static List<(double, double, int)> _diarize({
    required String segmentation,
    required String embedding,
    required Uint8List pcm16,
    required int sampleRate,
    required int numThreads,
  }) {
    sherpa.initBindings();
    final diarizer = sherpa.OfflineSpeakerDiarization(
      sherpa.OfflineSpeakerDiarizationConfig(
        segmentation: sherpa.OfflineSpeakerSegmentationModelConfig(
          pyannote: sherpa.OfflineSpeakerSegmentationPyannoteModelConfig(model: segmentation),
          numThreads: numThreads,
          debug: false,
        ),
        embedding: sherpa.SpeakerEmbeddingExtractorConfig(
          model: embedding,
          numThreads: numThreads,
          debug: false,
        ),
      ),
    );
    try {
      var samples = pcm16ToFloats(pcm16);
      // The front-end wants exactly its own rate; the wearable's pcm8 codec
      // delivers 8 kHz.
      final expected = diarizer.sampleRate;
      if (expected > 0 && expected != sampleRate) {
        samples = resampleLinear(samples, sampleRate, expected);
      }
      return [
        for (final s in diarizer.process(samples: samples)) (s.start, s.end, s.speaker),
      ];
    } finally {
      diarizer.free();
    }
  }
}
