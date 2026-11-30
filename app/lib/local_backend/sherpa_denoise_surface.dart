import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_backend/embedded.dart';
import 'package:omi/local_backend/audio_convert.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// `local-denoise` card: streaming speech enhancement through sherpa-onnx
/// GTCRN (23.7K parameters, real-time factor well under 1 — cheap enough for
/// the main isolate, unlike the per-capture models). PCM16 in, PCM16 out.
///
/// Ported from the cochlearimplant_flutter `SherpaDenoiser`: lazy load, and
/// a session that fails once stays a passthrough for the rest of the capture
/// so a broken model never turns into a retry per chunk.
class SherpaDenoiseSurface implements DenoiseSurface {
  SherpaDenoiseSurface({required this.modelPath});

  /// `gtcrn_simple.onnx` under the models root. Known at construction so
  /// [create] can stay synchronous.
  final String modelPath;

  @override
  DenoiseSession create() => _GtcrnSession(modelPath);
}

class _GtcrnSession implements DenoiseSession {
  _GtcrnSession(this._modelPath);

  final String _modelPath;
  sherpa.OnlineSpeechDenoiser? _denoiser;
  bool _loaded = false;

  @override
  Uint8List process(Uint8List pcm16, {int sampleRate = 16000}) {
    if (_loaded && _denoiser == null) return pcm16; // failed earlier: passthrough
    if (!_loaded) {
      _loaded = true;
      if (!File(_modelPath).existsSync()) return pcm16;
      try {
        sherpa.initBindings();
        _denoiser = sherpa.OnlineSpeechDenoiser(
          sherpa.OnlineSpeechDenoiserConfig(
            model: sherpa.OfflineSpeechDenoiserModelConfig(
              gtcrn: sherpa.OfflineSpeechDenoiserGtcrnModelConfig(model: _modelPath),
              debug: false,
            ),
          ),
        );
      } catch (_) {
        return pcm16;
      }
    }
    try {
      final audio = _denoiser!.run(samples: pcm16ToFloats(pcm16), sampleRate: sampleRate);
      if (audio.samples.isEmpty) return pcm16;
      return floatsToPcm16(audio.samples);
    } catch (_) {
      _denoiser?.free();
      _denoiser = null;
      return pcm16;
    }
  }

  @override
  void free() {
    _denoiser?.free();
    _denoiser = null;
  }
}
