import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';

void main() {
  test('normalize scales to unit length and tolerates zero', () {
    final v = normalizeEmbedding(Float32List.fromList([3, 4]));
    expect(v[0], closeTo(0.6, 1e-6));
    expect(v[1], closeTo(0.8, 1e-6));
    final zero = normalizeEmbedding(Float32List.fromList([0, 0]));
    expect(zero, everyElement(0));
    expect(zero, everyElement(predicate<double>((d) => !d.isNaN)));
  });

  test('averageEmbeddings averages elementwise', () {
    final a = Float32List.fromList([1, 0]);
    final b = Float32List.fromList([0, 1]);
    final avg = averageEmbeddings([a, b]);
    expect(avg[0], closeTo(0.5, 1e-6));
    expect(avg[1], closeTo(0.5, 1e-6));
  });

  test('buildOwnerVoiceprint normalizes the average', () {
    final v = buildOwnerVoiceprint(
      embeddings: [Float32List.fromList([3, 4]), Float32List.fromList([3, 4])],
      sampleSeconds: 6,
      now: DateTime.utc(2026, 1, 2),
    );
    expect(v.dim, 2);
    expect(v.embedding[0], closeTo(0.6, 1e-6));
    expect(v.createdAt, DateTime.utc(2026, 1, 2));
    expect(v.sampleSeconds, 6);
  });

  test('save, load and delete round-trip in a temp dir', () async {
    final dir = await Directory.systemTemp.createTemp('voiceprint-test');
    Future<Directory> provider() async => dir;
    final value = buildOwnerVoiceprint(
      embeddings: [Float32List.fromList([1, 0])],
      sampleSeconds: 5,
    );
    await saveOwnerVoiceprint(value, directory: provider);
    final loaded = await loadOwnerVoiceprint(directory: provider);
    expect(loaded, isNotNull);
    expect(loaded!.embedding, value.embedding);
    await deleteOwnerVoiceprint(directory: provider);
    expect(await loadOwnerVoiceprint(directory: provider), isNull);
    await dir.delete(recursive: true);
  });

  test('corrupt owner.json is treated as absent', () async {
    final dir = await Directory.systemTemp.createTemp('voiceprint-bad');
    Future<Directory> provider() async => dir;
    await File('${dir.path}/owner.json').writeAsString('{nope');
    expect(await loadOwnerVoiceprint(directory: provider), isNull);
    await dir.delete(recursive: true);
  });
}