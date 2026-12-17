import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'package:omi/local_backend/audio_convert.dart';
import 'package:omi/local_backend/on_device_models.dart';

/// The owner's stored voiceprint: a fixed-dimension speaker embedding only.
/// Raw audio is never persisted — the page computes this and deletes the PCM.
class OwnerVoiceprint {
  const OwnerVoiceprint({
    required this.embedding,
    required this.dim,
    required this.createdAt,
    required this.sampleSeconds,
  });

  final Float32List embedding;
  final int dim;
  final DateTime createdAt;
  final double sampleSeconds;

  Map<String, Object?> toJson() => {
        'version': 1,
        'dim': dim,
        'embedding': embedding.toList(),
        'createdAt': createdAt.toIso8601String(),
        'sampleSeconds': sampleSeconds,
      };

  static OwnerVoiceprint? fromJson(Object? json) {
    if (json is! Map) return null;
    final raw = json['embedding'];
    if (raw is! List) return null;
    final embedding = Float32List.fromList([for (final v in raw) (v as num).toDouble()]);
    final dim = json['dim'] is int ? json['dim'] as int : embedding.length;
    if (dim != embedding.length || embedding.isEmpty) return null;
    final created = DateTime.tryParse('${json['createdAt']}');
    if (created == null) return null;
    final seconds = json['sampleSeconds'];
    return OwnerVoiceprint(
      embedding: embedding,
      dim: dim,
      createdAt: created,
      sampleSeconds: seconds is num ? seconds.toDouble() : 0,
    );
  }
}

Float32List normalizeEmbedding(Float32List value) {
  var sum = 0.0;
  for (final v in value) {
    sum += v * v;
  }
  final norm = math.sqrt(sum);
  if (norm == 0 || !norm.isFinite) return Float32List(value.length);
  return Float32List.fromList([for (final v in value) v / norm]);
}

Float32List averageEmbeddings(List<Float32List> values) {
  if (values.isEmpty) throw ArgumentError('no embeddings');
  final dim = values.first.length;
  final out = Float32List(dim);
  for (final v in values) {
    if (v.length != dim) throw ArgumentError('embedding dimension mismatch');
    for (var i = 0; i < dim; i++) {
      out[i] += v[i];
    }
  }
  for (var i = 0; i < dim; i++) {
    out[i] /= values.length;
  }
  return out;
}

OwnerVoiceprint buildOwnerVoiceprint({
  required List<Float32List> embeddings,
  required double sampleSeconds,
  DateTime? now,
}) {
  final averaged = averageEmbeddings(embeddings);
  return OwnerVoiceprint(
    embedding: normalizeEmbedding(averaged),
    dim: averaged.length,
    createdAt: (now ?? DateTime.now()).toUtc(),
    sampleSeconds: sampleSeconds,
  );
}

Future<Directory> _defaultDirectory() async {
  final support = await getApplicationSupportDirectory();
  return Directory('${support.path}/voiceprint');
}

Future<File> _file(Future<Directory> Function() directory) async {
  final dir = await directory();
  await dir.create(recursive: true);
  return File('${dir.path}/owner.json');
}

Future<OwnerVoiceprint?> loadOwnerVoiceprint({Future<Directory> Function()? directory}) async {
  try {
    final file = await _file(directory ?? _defaultDirectory);
    if (!await file.exists()) return null;
    return OwnerVoiceprint.fromJson(jsonDecode(await file.readAsString()));
  } catch (_) {
    return null;
  }
}

Future<void> saveOwnerVoiceprint(OwnerVoiceprint value, {Future<Directory> Function()? directory}) async {
  final file = await _file(directory ?? _defaultDirectory);
  await file.writeAsString(jsonEncode(value.toJson()), flush: true);
}

Future<void> deleteOwnerVoiceprint({Future<Directory> Function()? directory}) async {
  final dir = await (directory ?? _defaultDirectory)();
  final file = File('${dir.path}/owner.json');
  if (await file.exists()) await file.delete();
}

Future<bool> ownerVoiceprintModelReady() => isOnDeviceModelDownloaded('local-diar');

/// Computes one normalized mean embedding from the recorded 16k mono PCM
/// chunks. Runs the sherpa extraction in a worker isolate; throws
/// [StateError] when the model is absent or no sample produced audio.
Future<OwnerVoiceprint> computeOwnerVoiceprint(List<Uint8List> samples, {int sampleRate = 16000}) async {
  if (samples.isEmpty) throw ArgumentError('no samples');
  final model = '${await modelsRoot()}/diar/embedding.onnx';
  if (!await File(model).exists()) {
    throw StateError('voiceprint model not downloaded');
  }
  final embeddings = await Isolate.run(() => _extractAll(model, samples, sampleRate));
  if (embeddings.any((e) => e.isEmpty)) throw StateError('no audio was voiced');
  final seconds = samples.fold<int>(0, (sum, s) => sum + s.length) / (sampleRate * 2);
  return buildOwnerVoiceprint(embeddings: embeddings, sampleSeconds: seconds);
}

/// The owner's voiceprint out of one recorded conversation.
///
/// The conversation is cut into [windowSeconds]-long windows and each window
/// is embedded on its own; the mean of those embeddings is the print. One
/// long window would be a single sample of a single moment, while a few
/// windows sit closer to the multi-prompt centroid the gate compares against.
///
/// Null when the model is missing or the conversation holds no speech.
Future<OwnerVoiceprint?> computeOwnerVoiceprintFromConversation(
  Uint8List pcm, {
  int sampleRate = 16000,
  int windowSeconds = 4,
}) async {
  if (pcm.isEmpty) return null;
  final windowBytes = windowSeconds * sampleRate * 2;
  final windows = <Uint8List>[];
  for (var offset = 0; offset + windowBytes <= pcm.length; offset += windowBytes) {
    windows.add(Uint8List.fromList(pcm.sublist(offset, offset + windowBytes)));
  }
  if (windows.isEmpty) windows.add(Uint8List.fromList(pcm));
  try {
    return await computeOwnerVoiceprint(windows, sampleRate: sampleRate);
  } on StateError {
    // The model is missing, or no window held speech: no print, no claim.
    return null;
  }
}

List<Float32List> _extractAll(String model, List<Uint8List> samples, int sampleRate) {
  sherpa.initBindings();
  final extractor = sherpa.SpeakerEmbeddingExtractor(
    config: sherpa.SpeakerEmbeddingExtractorConfig(model: model, numThreads: 1, debug: false),
  );
  try {
    return [
      for (final pcm in samples) _extractOne(extractor, pcm, sampleRate),
    ];
  } finally {
    extractor.free();
  }
}

Float32List _extractOne(sherpa.SpeakerEmbeddingExtractor extractor, Uint8List pcm, int sampleRate) {
  final stream = extractor.createStream();
  try {
    stream.acceptWaveform(samples: pcm16ToFloats(pcm), sampleRate: sampleRate);
    return extractor.isReady(stream) ? extractor.compute(stream) : Float32List(0);
  } finally {
    stream.free();
  }
}
