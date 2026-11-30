import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_backend/embedded.dart';
import 'package:omi/local_backend/audio_convert.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/utils/audio/wav_bytes.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Speaker id encoded in a voice id: `'2'`, `'melo-2'`, `'zh_en:2'` all mean
/// 2; anything else is the default speaker 0. (The melo model exposes three
/// speakers: 0 zh-female, 1 zh-male, 2 en.)
int speakerIdOf(String? voiceId) {
  if (voiceId == null || voiceId.isEmpty) return 0;
  final match = RegExp(r'(\d+)\s*$').firstMatch(voiceId);
  final id = match == null ? null : int.tryParse(match.group(1)!);
  return id ?? 0;
}

/// `local-tts-sherpa` card: vits-melo-tts-zh_en int8 through sherpa-onnx,
/// in-process. Returns 16-bit WAV at the model's rate (the router tags RIFF
/// replies `audio/wav`). The speaker comes from [speakerIdOf] on the request's
/// voice id; speed stays 1.0 — the wire request carries no speed field.
///
/// sherpa_onnx 2.0.3 does not forward the VITS `dict_dir`, so the lexicon
/// is looked up per UTF-8 character instead of per jieba word: fine for most
/// text, a little weaker on polyphones than the reference C++ setup.
class SherpaTtsSurface implements TtsSurface {
  SherpaTtsSurface({this.numThreads = 2});

  final int numThreads;

  @override
  Future<Uint8List> synthesize(TtsRequest req) async {
    if (!await isOnDeviceModelDownloaded('local-tts-sherpa')) {
      throw TtsException('sherpa tts model not downloaded (请在供应商卡片里下载 Melo TTS 模型)');
    }
    final dir = '${await modelsRoot()}/tts/melo';
    // Synthesis is a long synchronous FFI call; a worker isolate keeps the
    // UI responsive. The engine is loaded per call — the model is small and
    // the alternative is a multi-second main-isolate stall.
    return Isolate.run(() => _synthesize(
          model: '$dir/model.int8.onnx',
          lexicon: '$dir/lexicon.txt',
          tokens: '$dir/tokens.txt',
          ruleFsts: '$dir/phone.fst,$dir/date.fst,$dir/number.fst',
          text: req.text,
          sid: speakerIdOf(req.voiceId),
          numThreads: numThreads,
        ));
  }

  static Uint8List _synthesize({
    required String model,
    required String lexicon,
    required String tokens,
    required String ruleFsts,
    required String text,
    required int sid,
    required int numThreads,
  }) {
    sherpa.initBindings();
    final tts = sherpa.OfflineTts(
      sherpa.OfflineTtsConfig(
        model: sherpa.OfflineTtsModelConfig(
          vits: sherpa.OfflineTtsVitsModelConfig(
            model: model,
            lexicon: lexicon,
            tokens: tokens,
          ),
          numThreads: numThreads,
          debug: false,
        ),
        ruleFsts: ruleFsts,
      ),
    );
    try {
      final audio = tts.generate(text: text, sid: sid, speed: 1.0);
      if (audio.samples.isEmpty || audio.sampleRate == 0) {
        throw TtsException('sherpa tts produced no audio');
      }
      return WavBytes.fromPcm(floatsToPcm16(audio.samples),
              sampleRate: audio.sampleRate, numChannels: 1)
          .asBytes();
    } finally {
      tts.free();
    }
  }
}
