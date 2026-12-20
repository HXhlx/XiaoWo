import 'dart:async';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';

void main() {
  /// Synthetic 16 kHz mono PCM16 that is not silence: the normal input the
  /// takes are recorded with. Never a real recording.
  Uint8List seconds(int s) => Uint8List.fromList(List<int>.generate(16000 * 2 * s, (i) => (i % 251) + 1));

  /// Synthetic silence: real bytes, every sample zero.
  Uint8List silentSeconds(int s) => Uint8List(16000 * 2 * s);

  /// A controller whose source hands its PCM sink to the test.
  OwnerVoiceprintController recorder({
    void Function(void Function(Uint8List pcm) onPcm)? onStart,
    Future<void> Function(void Function(Uint8List pcm) onPcm)? start,
    void Function()? onStop,
    ComputeVoiceprint? compute,
  }) =>
      OwnerVoiceprintController(
        startMic: start ?? (onPcm) async => onStart?.call(onPcm),
        stopMic: onStop ?? () {},
        compute: compute,
      );

  test('accepts a long-enough sample and advances the prompt', () async {
    void Function(Uint8List)? feed;
    final c = recorder(onStart: (onPcm) => feed = onPcm);
    await c.startRecording();
    feed!(seconds(6));
    await c.stopRecording();
    expect(c.error, isNull);
    expect(c.promptIndex, 1);
    expect(c.samples, hasLength(1));
  });

  test('rejects samples shorter than five seconds', () async {
    void Function(Uint8List)? feed;
    final c = recorder(onStart: (onPcm) => feed = onPcm);
    await c.startRecording();
    feed!(seconds(2));
    await c.stopRecording();
    expect(c.promptIndex, 0);
    expect(c.samples, isEmpty);
    expect(c.error, isNotNull);
  });

  test('finish requires all three samples', () async {
    final c = recorder(
      compute: (_) async => buildOwnerVoiceprint(
        embeddings: [
          Float32List.fromList([1, 0])
        ],
        sampleSeconds: 5,
      ),
    );
    await c.startRecording();
    await c.stopRecording();
    final result = await c.finish();
    expect(result, isNull);
    expect(c.error, isNotNull);
  });

  test('a take with no audio at all is told apart from a short one', () async {
    final quiet = recorder();
    await quiet.startRecording();
    await quiet.stopRecording();
    expect(quiet.error, 'no_audio');
    expect(quiet.samples, isEmpty);
    expect(quiet.promptIndex, 0);

    void Function(Uint8List)? feed;
    final c = recorder(onStart: (onPcm) => feed = onPcm);
    await c.startRecording();
    feed!(seconds(2));
    await c.stopRecording();
    expect(c.error, 'too_short');
    expect(c.samples, isEmpty);
    expect(c.promptIndex, 0);

    // The sentence stays open: the reader can say it again.
    await c.startRecording();
    feed!(seconds(6));
    await c.stopRecording();
    expect(c.error, isNull);
    expect(c.promptIndex, 1);
    expect(c.samples, hasLength(1));
  });

  test('a take that is entirely silence is not a sentence', () async {
    void Function(Uint8List)? feed;
    final c = recorder(onStart: (onPcm) => feed = onPcm);
    await c.startRecording();
    feed!(silentSeconds(6));
    await c.stopRecording();
    expect(c.error, 'no_audio');
    expect(c.samples, isEmpty);
    expect(c.promptIndex, 0);

    // The sentence stays open and a voiced retry is taken.
    await c.startRecording();
    feed!(seconds(6));
    await c.stopRecording();
    expect(c.error, isNull);
    expect(c.samples, hasLength(1));
    expect(c.promptIndex, 1);
  });

  test('the wall clock on a silent take reports no audio', () {
    fakeAsync((async) {
      void Function(Uint8List)? feed;
      final c = recorder(onStart: (onPcm) => feed = onPcm);
      c.startRecording();
      async.flushMicrotasks();
      feed!(silentSeconds(6));
      async.elapse(const Duration(seconds: 15));
      async.flushMicrotasks();
      expect(c.recording, isFalse);
      expect(c.error, 'no_audio');
      expect(c.samples, isEmpty);
    });
  });

  test('the wall clock ends a take and never stands in for audio', () {
    fakeAsync((async) {
      final quiet = recorder();
      quiet.startRecording();
      async.flushMicrotasks();
      async.elapse(const Duration(seconds: 15));
      async.flushMicrotasks();
      expect(quiet.recording, isFalse);
      expect(quiet.error, 'no_audio');
      expect(quiet.samples, isEmpty);
    });

    fakeAsync((async) {
      void Function(Uint8List)? feed;
      final c = recorder(onStart: (onPcm) => feed = onPcm);
      c.startRecording();
      async.flushMicrotasks();
      feed!(seconds(3));
      async.elapse(const Duration(seconds: 15));
      async.flushMicrotasks();
      expect(c.recording, isFalse);
      expect(c.error, 'too_short');
      expect(c.samples, isEmpty);
    });
  });

  test('a take longer than the maximum is capped', () {
    fakeAsync((async) {
      void Function(Uint8List)? feed;
      final c = recorder(onStart: (onPcm) => feed = onPcm);
      c.startRecording();
      async.flushMicrotasks();
      feed!(seconds(20));
      async.elapse(const Duration(seconds: 15));
      async.flushMicrotasks();
      expect(c.samples, hasLength(1));
      expect(c.samples.first.length, 16000 * 2 * 15);
    });
  });

  test('three sentences are the whole enrolment', () async {
    void Function(Uint8List)? feed;
    final c = recorder(onStart: (onPcm) => feed = onPcm);
    for (var i = 0; i < 3; i++) {
      await c.startRecording();
      feed!(seconds(6));
      await c.stopRecording();
    }
    expect(c.samples, hasLength(3));
    await c.startRecording();
    expect(c.recording, isFalse);
    expect(c.samples, hasLength(3));
  });

  test('late audio from an earlier take does not reach the next one', () async {
    final feeds = <void Function(Uint8List)>[];
    final c = recorder(onStart: feeds.add);
    await c.startRecording();
    await c.stopRecording();
    expect(c.error, 'no_audio');

    await c.startRecording();
    feeds.first(seconds(6));
    await c.stopRecording();
    expect(c.error, 'no_audio');
    expect(c.samples, isEmpty);
  });

  test('the mic is released once per take and reset releases it too', () async {
    var stops = 0;
    void Function(Uint8List)? feed;
    final c = recorder(onStart: (onPcm) => feed = onPcm, onStop: () => stops++);
    await c.startRecording();
    feed!(seconds(6));
    await c.stopRecording();
    await c.stopRecording();
    expect(stops, 1);

    await c.startRecording();
    c.reset();
    expect(stops, 2);
    expect(c.recording, isFalse);
    expect(c.samples, isEmpty);
  });

  test('a take cancelled while the source is starting releases the source once', () async {
    var stops = 0;
    final starting = Completer<void>();
    final c = recorder(start: (_) => starting.future, onStop: () => stops++);
    final pending = c.startRecording();
    c.reset();
    expect(stops, 1);
    starting.complete();
    await pending;
    expect(stops, 1);
  });

  test('a late start does not stop the source a newer take owns', () async {
    var stops = 0;
    var starts = 0;
    final first = Completer<void>();
    final second = Completer<void>();
    final c = recorder(
      start: (_) {
        starts++;
        return starts == 1 ? first.future : second.future;
      },
      onStop: () => stops++,
    );
    final pendingFirst = c.startRecording();
    c.reset();
    final pendingSecond = c.startRecording();
    first.complete();
    await pendingFirst;
    expect(stops, 1);
    second.complete();
    await pendingSecond;
    expect(stops, 1);
    c.reset();
    expect(stops, 2);
  });

  test('a cancelled take is not a sentence and keeps the ones already taken', () async {
    var stops = 0;
    void Function(Uint8List)? feed;
    final c = recorder(onStart: (onPcm) => feed = onPcm, onStop: () => stops++);
    await c.startRecording();
    feed!(seconds(6));
    await c.stopRecording();
    expect(c.samples, hasLength(1));

    await c.startRecording();
    feed!(seconds(4));
    c.cancelRecording();
    expect(c.recording, isFalse);
    expect(c.recordedSeconds, 0);
    expect(c.samples, hasLength(1));
    expect(c.promptIndex, 1);
    expect(stops, 2);
  });

  test('a refused permission and a busy mic keep their own code', () async {
    final denied = recorder(start: (_) async => throw StateError('permission_denied'));
    await denied.startRecording();
    expect(denied.error, 'permission_denied');

    final busy = recorder(start: (_) async => throw StateError('mic_busy'));
    await busy.startRecording();
    expect(busy.error, 'mic_busy');

    final other = recorder(start: (_) async => throw StateError('something else'));
    await other.startRecording();
    expect(other.error, 'recording_failed');
  });

  test('a start that fails after the page left does not notify a disposed controller', () async {
    final c = recorder(start: (_) async => throw StateError('permission_denied'));
    final pending = c.startRecording();
    c.dispose();
    await pending;
  });

  test('a failed embedding keeps the takes and can be tried again', () async {
    var attempts = 0;
    void Function(Uint8List)? feed;
    final c = recorder(
      onStart: (onPcm) => feed = onPcm,
      compute: (_) async {
        attempts++;
        if (attempts == 1) throw StateError('model missing');
        return buildOwnerVoiceprint(
          embeddings: [
            Float32List.fromList([1, 0])
          ],
          sampleSeconds: 5,
        );
      },
    );
    for (var i = 0; i < 3; i++) {
      await c.startRecording();
      feed!(seconds(6));
      await c.stopRecording();
    }
    final failed = await c.finish();
    expect(failed, isNull);
    expect(c.error, 'compute_failed');
    expect(c.samples, hasLength(3));

    final retried = await c.finish();
    expect(retried, isNotNull);
    expect(c.error, isNull);
    expect(attempts, 2);
  });

  test('the progress follows the real audio, not the clock', () async {
    var notifications = 0;
    void Function(Uint8List)? feed;
    final c = recorder(onStart: (onPcm) => feed = onPcm);
    c.addListener(() => notifications++);
    await c.startRecording();
    final afterStart = notifications;
    expect(c.recordedSeconds, 0);

    feed!(Uint8List(16000));
    expect(c.recordedSeconds, 0);
    expect(notifications, afterStart);

    feed!(seconds(2));
    expect(c.recordedSeconds, 2);
    expect(notifications, afterStart + 1);
    await c.stopRecording();
  });
}
