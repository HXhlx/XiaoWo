/// On-demand model downloads for the on-device provider cards
/// (`local-whisper`, `local-sensevoice`, and the other `requiresModel` cards).
/// Nothing downloads until the user picks the card on the provider-cards
/// page; the bytes come from domestic mirrors (hf-mirror.com, CN CDN) with
/// huggingface.co as the backup, or the k2-fsa GitHub release when a model
/// has no HF copy at all.
///
/// Files land in `<app support>/models/` — the same tree
/// `FreemiumTranscriptionService` and the whisper surface already read.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;

import 'package:path_provider/path_provider.dart';

/// One downloadable artifact of an on-device card.
class OnDeviceModelFile {
  const OnDeviceModelFile(this.relativePath, this.mirrorUrls, {this.archiveMembers = const {}});

  /// Path under `<app support>/models/`.
  final String relativePath;

  /// Mirrors tried in order — domestic first.
  final List<String> mirrorUrls;

  /// Non-empty for a `.tar.bz2` artifact: archive member (path relative to
  /// the archive's top-level directory) -> file name written under
  /// [relativePath]. Plain files leave it empty.
  final Map<String, String> archiveMembers;
}

const _hf = 'https://hf-mirror.com/';
const _hfBackup = 'https://huggingface.co/';
const _githubRelease = 'https://github.com/k2-fsa/sherpa-onnx/releases/download/';

/// Catalog of on-demand models. Sizes are the published blob sizes (what
/// `Content-Length` reports), kept honest for progress display.
const Map<String, List<OnDeviceModelFile>> kOnDeviceModels = {
  'local-whisper': [
    OnDeviceModelFile('ggml-tiny.bin', [
      '${_hf}ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin',
      '${_hfBackup}ggerganov/whisper.cpp/resolve/main/ggml-tiny.bin',
    ]),
  ],
  'local-sensevoice': [
    OnDeviceModelFile('asr/model.int8.onnx', [
      '${_hf}csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/model.int8.onnx',
      '${_hfBackup}csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/model.int8.onnx',
    ]),
    OnDeviceModelFile('asr/tokens.txt', [
      '${_hf}csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/tokens.txt',
      '${_hfBackup}csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/main/tokens.txt',
    ]),
  ],
  // Embedding engine: bge-base-zh int8 ONNX + WordPiece vocab. Default
  // selection of the local-embed card's static list.
  'local-embed': [
    OnDeviceModelFile('embed/bge-base-zh/model_int8.onnx', [
      '${_hf}Xenova/bge-base-zh-v1.5/resolve/main/onnx/model_int8.onnx',
      '${_hfBackup}Xenova/bge-base-zh-v1.5/resolve/main/onnx/model_int8.onnx',
    ]),
    OnDeviceModelFile('embed/bge-base-zh/vocab.txt', [
      '${_hf}Xenova/bge-base-zh-v1.5/resolve/main/vocab.txt',
      '${_hfBackup}Xenova/bge-base-zh-v1.5/resolve/main/vocab.txt',
    ]),
  ],
  // On-device LLM: Qwen3 0.6B Q4_K_M GGUF (llama.cpp via llama_cpp_dart).
  'local-llm': [
    OnDeviceModelFile('llm/qwen3-0.6b-q4_k_m.gguf', [
      '${_hf}unsloth/Qwen3-0.6B-GGUF/resolve/main/Qwen3-0.6B-Q4_K_M.gguf',
      '${_hfBackup}unsloth/Qwen3-0.6B-GGUF/resolve/main/Qwen3-0.6B-Q4_K_M.gguf',
    ]),
  ],
  // Neural TTS: vits-melo-tts-zh_en int8 (53.5MB) + lexicon + tokens, plus
  // the three rule fsts for phone/date/number reading. The jieba dict dir is
  // left out: sherpa_onnx 2.0.3 cannot forward the VITS `dict_dir`.
  'local-tts-sherpa': [
    OnDeviceModelFile('tts/melo/model.int8.onnx', [
      '${_hf}csukuangfj/vits-melo-tts-zh_en/resolve/main/model.int8.onnx',
      '${_hfBackup}csukuangfj/vits-melo-tts-zh_en/resolve/main/model.int8.onnx',
    ]),
    OnDeviceModelFile('tts/melo/lexicon.txt', [
      '${_hf}csukuangfj/vits-melo-tts-zh_en/resolve/main/lexicon.txt',
      '${_hfBackup}csukuangfj/vits-melo-tts-zh_en/resolve/main/lexicon.txt',
    ]),
    OnDeviceModelFile('tts/melo/tokens.txt', [
      '${_hf}csukuangfj/vits-melo-tts-zh_en/resolve/main/tokens.txt',
      '${_hfBackup}csukuangfj/vits-melo-tts-zh_en/resolve/main/tokens.txt',
    ]),
    OnDeviceModelFile('tts/melo/phone.fst', [
      '${_hf}csukuangfj/vits-melo-tts-zh_en/resolve/main/phone.fst',
      '${_hfBackup}csukuangfj/vits-melo-tts-zh_en/resolve/main/phone.fst',
    ]),
    OnDeviceModelFile('tts/melo/date.fst', [
      '${_hf}csukuangfj/vits-melo-tts-zh_en/resolve/main/date.fst',
      '${_hfBackup}csukuangfj/vits-melo-tts-zh_en/resolve/main/date.fst',
    ]),
    OnDeviceModelFile('tts/melo/number.fst', [
      '${_hf}csukuangfj/vits-melo-tts-zh_en/resolve/main/number.fst',
      '${_hfBackup}csukuangfj/vits-melo-tts-zh_en/resolve/main/number.fst',
    ]),
  ],
  // Speaker diarization: pyannote segmentation (6MB) + 3D-Speaker CAM++ zh/en
  // embedding (27MB).
  'local-diar': [
    OnDeviceModelFile('diar/segmentation.onnx', [
      '${_hf}csukuangfj/sherpa-onnx-pyannote-segmentation-3-0/resolve/main/model.onnx',
      '${_hfBackup}csukuangfj/sherpa-onnx-pyannote-segmentation-3-0/resolve/main/model.onnx',
    ]),
    OnDeviceModelFile('diar/embedding.onnx', [
      '${_hf}csukuangfj/speaker-embedding-models/resolve/main/3dspeaker_speech_campplus_sv_zh-cn_16k-common.onnx',
      '${_hfBackup}csukuangfj/speaker-embedding-models/resolve/main/3dspeaker_speech_campplus_sv_zh-cn_16k-common.onnx',
    ]),
  ],
  // Streaming denoise: GTCRN (535KB). Only the k2-fsa GitHub release hosts
  // it — there is no HF copy to mirror. Official checksum verified:
  // sha256 e77603ac0c23dac3227dd2d7135b3a585cbee2679048aecfa886657d3ae1b534.
  'local-denoise': [
    OnDeviceModelFile('denoise/gtcrn_simple.onnx', [
      '${_githubRelease}speech-enhancement-models/gtcrn_simple.onnx',
    ]),
  ],
  // Keyword spotting: zipformer wenetspeech 3.3M. Published only as a
  // tar.bz2 on the k2-fsa release; the int8 epoch-12 trio + tokens come out
  // of it (~5MB on disk, 33MB download).
  'local-kws': [
    OnDeviceModelFile('kws', [
      '${_githubRelease}kws-models/sherpa-onnx-kws-zipformer-wenetspeech-3.3M-2024-01-01.tar.bz2',
    ], archiveMembers: {
      'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx': 'encoder.int8.onnx',
      'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx': 'decoder.int8.onnx',
      'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx': 'joiner.int8.onnx',
      'tokens.txt': 'tokens.txt',
    }),
  ],
  // Punctuation: ct-transformer zh-en int8 (75.5MB). The HF copy was
  // verified byte-identical (sha256 65a3fb9f5ad7bfb96bf69e0dc4481df97f6ee6
  // 0513c1d94ce981ba6effd524b1) to the model inside the official k2-fsa
  // release tarball.
  'local-punct': [
    OnDeviceModelFile('punct/model.int8.onnx', [
      '${_hf}lorneluo/sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8/resolve/main/model.int8.onnx',
      '${_hfBackup}lorneluo/sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8/resolve/main/model.int8.onnx',
    ]),
  ],
};

/// Human-facing sizes for the card's download prompt (bytes).
const Map<String, int> kOnDeviceModelSizeBytes = {
  'local-whisper': 77691713, // ggml tiny
  'local-sensevoice': 239549435, // model.int8.onnx + tokens.txt
  'local-embed': 102517333, // bge-base-zh int8 + vocab
  'local-llm': 396705472, // Qwen3-0.6B Q4_K_M gguf
  'local-tts-sherpa': 60568022, // model.int8.onnx + lexicon + tokens + 3 rule fsts
  'local-diar': 34274052, // segmentation + CAM++ embedding
  'local-denoise': 535638, // gtcrn_simple.onnx
  'local-kws': 32654866, // the tar.bz2 (≈5MB on disk after extraction)
  'local-punct': 75519198, // ct-transformer int8
};

/// Progress of one download: 0–1 per file plus the file name.
class OnDeviceModelProgress {
  const OnDeviceModelProgress({required this.file, required this.fraction});
  final String file;
  final double fraction;
}

/// Whether the shared SenseVoice model is being fetched right now (or a download
/// was just decided and is about to start). While true, waiting recordings must
/// not auto-upload: the backend's ASR chain would fall past the still-missing
/// SenseVoice to whisper and mint hallucinated conversations (B3 D-B3-1). The
/// uploader queues them and drains once the model is on disk. Both download
/// entry points (settings and [OnDeviceSttPreparer]) set this around their fetch.
abstract final class SenseVoiceDownload {
  static bool inProgress = false;
}

/// Downloads all files of [channelId]'s model into the app's models dir,
/// reporting per-file progress. Throws [HttpException] on total failure
/// (every mirror refused). Returns total bytes downloaded.
Future<int> downloadOnDeviceModel(
  String channelId, {
  required void Function(OnDeviceModelProgress) onProgress,
  http.Client? client,
}) async {
  final files = kOnDeviceModels[channelId];
  if (files == null) throw ArgumentError('no on-demand model for $channelId');
  final modelsDir = Directory(await modelsRoot());
  await modelsDir.create(recursive: true);
  final c = client ?? http.Client();
  var totalBytes = 0;
  try {
    for (final f in files) {
      final targets = [for (final rel in _relativeTargets(f)) File('${modelsDir.path}/$rel')];
      Object? lastErr;
      var saved = false;
      for (final url in f.mirrorUrls) {
        try {
          final res = await c.send(http.Request('GET', Uri.parse(url)));
          if (res.statusCode != 200) {
            lastErr = HttpException('${res.statusCode} from $url');
            continue;
          }
          final total = res.contentLength ?? 0;
          var received = 0;
          void tick(int n) {
            received += n;
            if (total > 0) {
              onProgress(OnDeviceModelProgress(file: f.relativePath, fraction: received / total));
            }
          }

          if (f.archiveMembers.isEmpty) {
            await targets.single.parent.create(recursive: true);
            final sink = targets.single.openWrite();
            try {
              await for (final chunk in res.stream) {
                sink.add(chunk);
                tick(chunk.length);
              }
              await sink.flush();
              await sink.close();
            } catch (e) {
              await sink.close().catchError((_) {});
              rethrow;
            }
          } else {
            // Bounded by the artifact size (the one archive today is 33MB);
            // the tar members are written out after the whole blob lands.
            final blob = BytesBuilder(copy: false);
            await for (final chunk in res.stream) {
              blob.add(chunk);
              tick(chunk.length);
            }
            await targets.first.parent.create(recursive: true);
            final extracted = extractArchiveMembers(blob.takeBytes(), f.archiveMembers);
            for (var i = 0; i < targets.length; i++) {
              await targets[i].writeAsBytes(extracted[i], flush: true);
            }
          }
          totalBytes += received;
          saved = true;
          break;
        } catch (e) {
          lastErr = e;
        }
      }
      if (!saved) {
        // Clean partial output so `isDownloaded` never sees a stub.
        for (final t in targets) {
          if (await t.exists()) await t.delete();
        }
        throw HttpException('download failed for ${f.relativePath}: $lastErr');
      }
    }
  } finally {
    c.close();
  }
  return totalBytes;
}

/// Pulls [members] out of a `.tar.bz2` blob. Returns the contents in the
/// map's iteration order (same order as the keys). A missing member throws
/// [HttpException] — a half-written model would otherwise look downloaded.
List<Uint8List> extractArchiveMembers(Uint8List tarBz2, Map<String, String> members) {
  final archive = TarDecoder().decodeBytes(BZip2Decoder().decodeBytes(tarBz2));
  final byName = {for (final f in archive) f.name: f};
  ArchiveFile member(String key) {
    // Members live under the archive's top-level directory; match the
    // path's tail so a renamed root does not matter.
    for (final e in byName.entries) {
      if (e.key == key || e.key.endsWith('/$key')) return e.value;
    }
    throw HttpException('archive is missing $key');
  }

  return [for (final key in members.keys) member(key).content];
}

/// Final file paths of one artifact under the models dir.
List<String> _relativeTargets(OnDeviceModelFile f) => f.archiveMembers.isEmpty
    ? [f.relativePath]
    : [for (final name in f.archiveMembers.values) '${f.relativePath}/$name'];

/// Whether every file of the channel's model exists (all non-empty).
Future<bool> isOnDeviceModelDownloaded(String channelId) async {
  final files = kOnDeviceModels[channelId];
  if (files == null) return false;
  final root = await modelsRoot();
  for (final f in files) {
    for (final rel in _relativeTargets(f)) {
      final file = File('$root/$rel');
      if (!await file.exists()) return false;
      if (await file.length() == 0) return false;
    }
  }
  return true;
}

/// Deletes the channel's model files (the card's "remove model" action).
Future<void> deleteOnDeviceModel(String channelId) async {
  final files = kOnDeviceModels[channelId];
  if (files == null) return;
  final root = await modelsRoot();
  for (final f in files) {
    for (final rel in _relativeTargets(f)) {
      final file = File('$root/$rel');
      if (await file.exists()) await file.delete();
    }
  }
}

/// Reads a downloaded model file's bytes (the sensevoice surface loads these).
Future<Uint8List> readOnDeviceModelFile(String channelId, String relativePath) async {
  return File('${await modelsRoot()}/$relativePath').readAsBytes();
}

/// Windows dev disk. Phone builds have no Z: and stay on app support.
const kWindowsModelsRoot = r'Z:\models\xiaowo';

/// Override for tests. Empty means the platform default.
const kModelsDirEnv = 'XIAOWO_MODELS_DIR';

@visibleForTesting
String? modelsRootOverrideForTesting;

/// Model root. On this machine that is `Z:\models\xiaowo`, with one folder
/// per kind (`asr`, `tts`, `embed`, `llm`, `vlm`, `diar`, `kws`, …).
Future<String> modelsRoot() async {
  final override = modelsRootOverrideForTesting;
  if (override != null && override.trim().isNotEmpty) {
    final dir = Directory(override.trim());
    await dir.create(recursive: true);
    return dir.path;
  }
  final fromEnv = Platform.environment[kModelsDirEnv];
  if (fromEnv != null && fromEnv.trim().isNotEmpty) {
    final dir = Directory(fromEnv.trim());
    await dir.create(recursive: true);
    return dir.path;
  }
  if (Platform.isWindows && await Directory(r'Z:\').exists()) {
    final dir = Directory(kWindowsModelsRoot);
    await dir.create(recursive: true);
    return dir.path;
  }
  final support = await getApplicationSupportDirectory();
  final dir = Directory('${support.path}/models');
  await dir.create(recursive: true);
  return dir.path;
}
