import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/local_backend/device_voiceprint_source.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/services/capture/capture_external_actions.dart';
import 'package:omi/services/services.dart';
import 'package:omi/utils/enums.dart';

/// A recorder of this app's own: it holds what it was given and nothing else.
class _FakeMic implements IMicRecorderService {
  _FakeMic({this.startGate});

  /// Holds [start] open until this completes, the way a recorder that is
  /// still coming up does.
  final Completer<void>? startGate;

  int starts = 0;
  int stops = 0;
  Function(Uint8List)? _bytes;
  bool _stopped = false;

  /// Hands one buffer to whoever is listening.
  void deliver(Uint8List bytes) {
    if (_stopped) return;
    _bytes?.call(bytes);
  }

  @override
  Future<void> start({
    required Function(Uint8List bytes) onByteReceived,
    Function()? onRecording,
    Function()? onStop,
    Function()? onInitializing,
    Function()? onStalled,
    Function(bool began)? onInterruption,
  }) async {
    starts++;
    _bytes = onByteReceived;
    final gate = startGate;
    if (gate != null) await gate.future;
  }

  @override
  Future<void> startBatch({
    Function()? onStop,
    Function(bool began)? onInterruption,
    Function()? onBatchStalled,
    Function(String code, String message)? onError,
  }) async {
    throw UnsupportedError('the enrolment never records a batch');
  }

  @override
  void stop() {
    stops++;
    _stopped = true;
    _bytes = null;
  }

  @override
  void probeStallAfterForeground() {}
}

/// A capture whose device-audio tap the test drives. The real
/// [DeviceVoiceprintSource] reads through it, so the decode path is the
/// production one. Nothing here touches a real device or real audio.
class _MockCapture extends CaptureProvider {
  _MockCapture(RecordingState state)
      : super(
          externalActions: const NoopCaptureExternalActions(),
          inProgressConversationLoader: () async {},
        ) {
    recordingState = state;
    addTearDown(dispose);
  }

  final listeners = <void Function(List<int> packet)>[];

  @override
  void addDeviceAudioListener(void Function(List<int> packet) listener) => listeners.add(listener);

  @override
  void removeDeviceAudioListener(void Function(List<int> packet) listener) => listeners.remove(listener);

  @override
  BleAudioCodec get pendantTapCodec => BleAudioCodec.pcm16;

  /// One wearable frame: a three-byte transport header and a PCM16 payload.
  void deliver(Uint8List pcm) {
    final packet = <int>[0, 0, 0, ...pcm];
    for (final listener in List.of(listeners)) {
      listener(packet);
    }
  }
}

/// One source under test, with the seams it needs and the recorders it made.
class _Harness {
  _Harness({
    CaptureProvider? capture,
    Future<bool> Function()? permission,
    IMicRecorderService Function()? micFactory,
  }) {
    source = OwnerVoiceprintSource(
      capture,
      micFactory: micFactory ??
          () {
            final mic = _FakeMic();
            mics.add(mic);
            return mic;
          },
      micPermission: permission ?? () async => true,
    );
  }

  final mics = <_FakeMic>[];
  late final OwnerVoiceprintSource source;

  /// The recorder of the take that is running.
  _FakeMic get mic => mics.single;
}

/// Simulated speech: a pattern that is never silent. A take must be judged on
/// the audio it carries, not on silence that the engine would still turn into
/// a voiceprint.
Uint8List _pcm(int seconds) {
  final bytes = Uint8List(16000 * 2 * seconds);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = (i % 251) + 1;
  }
  return bytes;
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  group('the phone microphone', () {
    test('records the sentence when no 小蜗 is streaming', () async {
      final harness = _Harness(capture: _MockCapture(RecordingState.stop));
      final controller = OwnerVoiceprintController(startMic: harness.source.start, stopMic: harness.source.stop);

      expect(harness.source.usesDevice, isFalse);

      await controller.startRecording();
      harness.mic.deliver(_pcm(6));
      await controller.stopRecording();

      expect(controller.samples, hasLength(1), reason: 'the sentence was recorded');
      expect(controller.error, isNull);
    });

    test('a refused permission starts nothing', () async {
      final harness = _Harness(permission: () async => false);

      await expectLater(
        harness.source.start((_) {}),
        throwsA(isA<StateError>().having((e) => e.message, 'message', OwnerVoiceprintSource.errorPermissionDenied)),
      );
      expect(harness.mics, isEmpty, reason: 'no recorder opens');
    });

    test('a microphone another recording holds starts nothing', () async {
      final harness = _Harness(capture: _MockCapture(RecordingState.record));

      await expectLater(
        harness.source.start((_) {}),
        throwsA(isA<StateError>().having((e) => e.message, 'message', OwnerVoiceprintSource.errorMicBusy)),
      );
      expect(harness.mics, isEmpty, reason: 'the other recording keeps the microphone');
    });

    test('a recording that starts while the permission is asked for keeps the microphone', () async {
      final capture = _MockCapture(RecordingState.stop);
      final harness = _Harness(
        capture: capture,
        permission: () async {
          capture.recordingState = RecordingState.record;
          return true;
        },
      );

      await expectLater(
        harness.source.start((_) {}),
        throwsA(isA<StateError>().having((e) => e.message, 'message', OwnerVoiceprintSource.errorMicBusy)),
      );
      expect(harness.mics, isEmpty, reason: 'the microphone went to another recording while we waited');
    });
  });

  group('the wearable', () {
    test('records the sentence from the 小蜗 and never opens the phone', () async {
      final capture = _MockCapture(RecordingState.deviceRecord);
      final harness = _Harness(capture: capture);
      final controller = OwnerVoiceprintController(startMic: harness.source.start, stopMic: harness.source.stop);

      expect(harness.source.usesDevice, isTrue);

      await controller.startRecording();
      capture.deliver(_pcm(6));
      await controller.stopRecording();

      expect(controller.samples, hasLength(1));
      expect(harness.mics, isEmpty, reason: 'the phone is not opened while the 小蜗 streams');
    });

    test('the three sentences keep one source', () async {
      final capture = _MockCapture(RecordingState.deviceRecord);
      final harness = _Harness(capture: capture);
      final controller = OwnerVoiceprintController(startMic: harness.source.start, stopMic: harness.source.stop);

      for (var i = 0; i < 3; i++) {
        await controller.startRecording();
        capture.deliver(_pcm(6));
        await controller.stopRecording();
      }

      expect(controller.samples, hasLength(3));
      expect(harness.mics, isEmpty, reason: 'no sentence comes from another microphone');
    });

    test('a 小蜗 that drops ends the take instead of moving to the phone', () async {
      final capture = _MockCapture(RecordingState.deviceRecord);
      final harness = _Harness(capture: capture);
      final controller = OwnerVoiceprintController(startMic: harness.source.start, stopMic: harness.source.stop);

      await controller.startRecording();
      capture.deliver(_pcm(6));
      await controller.stopRecording();
      expect(controller.samples, hasLength(1));

      // The 小蜗 drops: the next take has no stream to record from.
      capture.recordingState = RecordingState.stop;
      await controller.startRecording();

      expect(controller.error, 'recording_failed');
      expect(harness.mics, isEmpty, reason: 'the phone does not take the 小蜗 place');
      expect(harness.source.usesDevice, isTrue, reason: 'the enrolment stays on the 小蜗');
    });
  });

  group('the take lifecycle', () {
    test('a take cancelled while the permission is asked for opens nothing', () async {
      final gate = Completer<bool>();
      final harness = _Harness(permission: () => gate.future);

      final pending = harness.source.start((_) {});
      harness.source.stop();
      gate.complete(true);
      await pending;

      expect(harness.mics, isEmpty, reason: 'no recorder opens behind a closed page');
    });

    test('a recorder that comes up late stops only the take it belongs to', () async {
      final gate = Completer<void>();
      final mics = <_FakeMic>[];
      final harness = _Harness(
        micFactory: () {
          final mic = _FakeMic(startGate: mics.isEmpty ? gate : null);
          mics.add(mic);
          return mic;
        },
      );
      final delivered = <Uint8List>[];

      // The first take's recorder is still coming up when the take is cancelled.
      final first = harness.source.start((_) {});
      await Future<void>.delayed(Duration.zero);
      harness.source.stop();

      // A new sentence starts and brings its own recorder.
      await harness.source.start(delivered.add);
      expect(mics, hasLength(2));

      // Audio from the cancelled take never reaches the new sentence.
      mics.first.deliver(_pcm(6));
      expect(delivered, isEmpty, reason: 'the cancelled take audio is not the new sentence');

      // The old recorder finally comes up: it is released, and it leaves the
      // running take alone.
      gate.complete();
      await first;
      expect(mics.first.stops, 1, reason: 'the cancelled recorder is released');
      expect(mics.last.stops, 0, reason: 'the running take keeps its recorder');

      mics.last.deliver(_pcm(6));
      harness.source.stop();
      expect(delivered, hasLength(1), reason: 'the new sentence is recorded');
      expect(mics.last.stops, 1, reason: 'the new recorder is released once');
    });

    test('late audio from a finished take is dropped', () async {
      final harness = _Harness();
      final delivered = <Uint8List>[];

      await harness.source.start(delivered.add);
      harness.mic.deliver(_pcm(6));
      harness.source.stop();
      harness.mic.deliver(_pcm(6));

      expect(delivered, hasLength(1), reason: 'the late buffer is dropped');
    });

    test('a refused permission can be retried', () async {
      var granted = false;
      final harness = _Harness(permission: () async => granted);
      final controller = OwnerVoiceprintController(startMic: harness.source.start, stopMic: harness.source.stop);

      await controller.startRecording();
      expect(controller.error, OwnerVoiceprintSource.errorPermissionDenied);
      expect(harness.mics, isEmpty);

      granted = true;
      await controller.startRecording();
      harness.mic.deliver(_pcm(6));
      await controller.stopRecording();

      expect(controller.samples, hasLength(1), reason: 'the retry records the sentence');
    });

    test('the source the enrolment used before never records without a 小蜗', () async {
      final capture = _MockCapture(RecordingState.stop);
      final source = DeviceVoiceprintSource(
        addListener: capture.addDeviceAudioListener,
        removeListener: capture.removeDeviceAudioListener,
        codec: () => capture.pendantTapCodec,
      );
      final controller = OwnerVoiceprintController(startMic: source.start, stopMic: source.stop);

      await controller.startRecording();
      await Future<void>.delayed(Duration.zero);
      await controller.stopRecording();

      expect(controller.samples, isEmpty, reason: 'no sentence was recorded');
      expect(controller.promptIndex, 0, reason: 'the enrolment did not advance');
    });
  });

  test('a capture in scope is not proof of a 小蜗', () {
    final capture = _MockCapture(RecordingState.stop);
    final harness = _Harness(capture: capture);

    expect(harness.source.usesDevice, isFalse, reason: 'the capture pulls no 小蜗 audio');

    capture.recordingState = RecordingState.deviceRecord;
    expect(harness.source.usesDevice, isTrue, reason: 'the capture is pulling the 小蜗 audio');

    capture.recordingState = RecordingState.record;
    expect(harness.source.usesDevice, isFalse);
  });
}
