import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/services/wake/wake_word_listener.dart';

void main() {
  test('does not start when disabled or model missing', () async {
    var started = false;
    final disabled = WakeWordListener.forTest(
      deps: WakeWordDeps(
        enabled: () async => false,
        modelReady: () async => true,
        createSpotter: () async => FakeSpotter(null),
        startMic: (_) async => started = true,
        stopMic: () {},
        foreground: () => true,
        openVoiceChat: () async {},
        notifyBackground: () async {},
      ),
    );
    await disabled.start();
    expect(disabled.isRunning, isFalse);
    expect(started, isFalse);

    final noModel = WakeWordListener.forTest(
      deps: WakeWordDeps(
        enabled: () async => true,
        modelReady: () async => false,
        createSpotter: () async => FakeSpotter(null),
        startMic: (_) async => started = true,
        stopMic: () {},
        foreground: () => true,
        openVoiceChat: () async {},
        notifyBackground: () async {},
      ),
    );
    await noModel.start();
    expect(noModel.isRunning, isFalse);
    expect(started, isFalse);
  });

  test('a hit opens chat voice once and honors the cooldown', () async {
    var opened = 0;
    void Function(Uint8List)? feed;
    final listener = WakeWordListener.forTest(
      deps: WakeWordDeps(
        enabled: () async => true,
        modelReady: () async => true,
        createSpotter: () async => FakeSpotter('小蜗助手'),
        startMic: (onPcm) async => feed = onPcm,
        stopMic: () {},
        foreground: () => true,
        openVoiceChat: () async => opened++,
        notifyBackground: () async {},
        now: () => DateTime.utc(2026, 1, 1),
      ),
    );
    await listener.start();
    expect(listener.isRunning, isTrue);
    feed!(Uint8List.fromList([1, 2, 3, 4]));
    await listener.debugSettle();
    expect(opened, 1);
    feed!(Uint8List.fromList([1, 2, 3, 4]));
    await listener.debugSettle();
    expect(opened, 1);
  });

  test('suspending during capture stops our mic and does not trigger', () async {
    var stopped = 0;
    var opened = 0;
    final listener = WakeWordListener.forTest(
      deps: WakeWordDeps(
        enabled: () async => true,
        modelReady: () async => true,
        createSpotter: () async => FakeSpotter('小蜗助手'),
        startMic: (_) async {},
        stopMic: () => stopped++,
        foreground: () => true,
        openVoiceChat: () async => opened++,
        notifyBackground: () async {},
        now: () => DateTime.utc(2026, 1, 1),
      ),
    );
    await listener.start();
    expect(listener.isRunning, isTrue);
    await listener.suspendForCapture();
    expect(stopped, greaterThanOrEqualTo(1));
    listener.onCaptureFrame([1, 2, 3, 4]);
    await listener.debugSettle();
    expect(opened, 0);
  });
  test('does not steal the mic when capture is already live', () async {
    var started = 0;
    var opened = 0;
    final taps = <void Function(List<int>)>[];
    final listener = WakeWordListener.forTest(
      deps: WakeWordDeps(
        enabled: () async => true,
        modelReady: () async => true,
        createSpotter: () async => FakeSpotter('小蜗助手'),
        startMic: (_) async => started++,
        stopMic: () {},
        foreground: () => true,
        openVoiceChat: () async => opened++,
        notifyBackground: () async {},
        now: () => DateTime.utc(2026, 1, 1),
      ),
    );
    listener.attachCaptureTap(add: taps.add, remove: taps.remove);
    listener.attachCaptureBusy(() => true);
    await listener.start();
    expect(started, 0);
    expect(taps, hasLength(1));
    taps.first([1, 2, 3, 4]);
    await listener.debugSettle();
    expect(opened, 0);
    await listener.resumeAfterCapture();
    expect(started, 1);
    expect(taps, isEmpty);
  });
}

class FakeSpotter implements WakeSpotter {
  FakeSpotter(this.hit);
  final String? hit;
  @override
  String? accept(Uint8List pcm16) => pcm16.isEmpty ? null : hit;
  @override
  void dispose() {}
}
