import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:omi/services/capture/chest_clip_store.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('chest_clip_store_');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('retain copies the clip into the durable directory', () async {
    final source = File('${root.path}/source.mov')..writeAsBytesSync([1, 2, 3]);
    final clips = Directory('${root.path}/clips');

    final retained = await ChestClipStore.retain(
      source,
      capturedAt: DateTime(2026, 1, 2, 3, 4, 5),
      directory: clips,
    );

    expect(retained.path, startsWith(clips.path));
    expect(retained.path, endsWith('.mov'));
    expect(retained.readAsBytesSync(), [1, 2, 3]);
    expect(source.existsSync(), isTrue, reason: 'retain copies; the caller owns the cache source');
  });

  test('retain never overwrites a clip captured in the same millisecond', () async {
    final source = File('${root.path}/source.mp4')..writeAsBytesSync([1]);
    final clips = Directory('${root.path}/clips');
    final at = DateTime(2026, 1, 2, 3, 4, 5);

    final first = await ChestClipStore.retain(source, capturedAt: at, directory: clips);
    final second = await ChestClipStore.retain(source, capturedAt: at, directory: clips);

    expect(first.path, isNot(second.path));
    expect(first.existsSync(), isTrue);
    expect(second.existsSync(), isTrue);
  });

  test('retain stamps the conversation id into the clip name', () async {
    final source = File('${root.path}/source.mp4')..writeAsBytesSync([1]);
    final clips = Directory('${root.path}/clips');

    final retained = await ChestClipStore.retain(
      source,
      capturedAt: DateTime(2026, 1, 2, 3, 4, 5),
      conversationId: 'conv-1234',
      directory: clips,
    );

    expect(retained.path, contains('chest_conv-1234_'));
    expect(retained.readAsBytesSync(), [1]);
  });

  test('retain without a conversation id keeps the legacy name', () async {
    final source = File('${root.path}/source.mp4')..writeAsBytesSync([1]);
    final clips = Directory('${root.path}/clips');

    final retained = await ChestClipStore.retain(
      source,
      capturedAt: DateTime(2026, 1, 2, 3, 4, 5),
      directory: clips,
    );

    expect(File(retained.path).uri.pathSegments.last, matches(RegExp(r'^chest_\d+_\d+\.mp4$')));
  });

  test('sweep removes clips older than 30 days and keeps fresh ones', () async {
    final clips = Directory('${root.path}/clips')..createSync(recursive: true);
    final now = DateTime(2026, 2, 1, 12);
    final old = File('${clips.path}/old.mp4')
      ..writeAsBytesSync([1])
      ..setLastModifiedSync(now.subtract(const Duration(days: 31)));
    final fresh = File('${clips.path}/fresh.mp4')
      ..writeAsBytesSync([2])
      ..setLastModifiedSync(now.subtract(const Duration(days: 29)));

    final removed = await ChestClipStore.sweep(directory: clips, now: now);

    expect(removed, 1);
    expect(old.existsSync(), isFalse);
    expect(fresh.existsSync(), isTrue);
  });
}
