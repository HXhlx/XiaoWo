import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/local_backend/wake_gate_engine.dart';
import 'package:omi/local_backend/wake_kws_listener.dart';
import 'package:omi/local_backend/wake_kws_worker.dart';
import 'package:omi/local_backend/wake_owner_gate.dart';

/// A spotter without a model: it records what the capture handed it and lets
/// the test say when a phrase was recognised.
class _FakeSpotter implements WakeKwsSpotter {
  _FakeSpotter({required this.onWindow, required this.onKeyword});

  final Future<void> Function(Uint8List windowPcm) onWindow;
  final void Function(String keyword) onKeyword;
  final List<List<int>> fed = [];
  bool closed = false;

  @override
  void feed(List<int> packet, BleAudioCodec codec) => fed.add(packet);

  @override
  void close() => closed = true;
}

WakeOwnerGate _gate({
  List<double>? owner = const [1, 0],
  List<double>? window = const [1, 0],
  void Function(WakeGateDecision)? onAccepted,
  void Function(WakeGateDecision)? onRejected,
}) {
  return WakeOwnerGate(
    embed: (_) async => window,
    loadOwner: () async => owner,
    onAccepted: onAccepted == null ? null : (d) async => onAccepted(d),
    onRejected: onRejected == null ? null : (d) async => onRejected(d),
  );
}

void main() {
  test('the capture tap feeds the spotter and the owner starts the execution', () async {
    final executed = <WakeGateDecision>[];
    _FakeSpotter? spotter;
    final listener = WakeKwsListener(
      gate: _gate(onAccepted: executed.add),
      modelDirectory: () async => '/models/kws',
      openSpotter: ({
        required modelDir,
        required keywordsLine,
        required onWindow,
        required onKeyword,
      }) async {
        spotter = _FakeSpotter(onWindow: onWindow, onKeyword: onKeyword);
        return spotter;
      },
    );

    expect(await listener.start(), isTrue);
    expect(listener.listening, isTrue);

    listener.acceptPacket([1, 2, 3, 4, 5], BleAudioCodec.pcm16);
    expect(spotter!.fed, hasLength(1));

    spotter!.onKeyword('小蜗助手');
    expect(listener.gate.phase, WakeGatePhase.wakeDetected);

    await spotter!.onWindow(Uint8List(16000 * 2 * 3));
    expect(executed, hasLength(1));
    expect(listener.gate.phase, WakeGatePhase.accepted);
  });

  test('a wake by somebody else never starts the execution', () async {
    final executed = <WakeGateDecision>[];
    final refused = <WakeGateDecision>[];
    _FakeSpotter? spotter;
    final listener = WakeKwsListener(
      gate: _gate(window: const [0, 1], onAccepted: executed.add, onRejected: refused.add),
      modelDirectory: () async => '/models/kws',
      openSpotter: ({
        required modelDir,
        required keywordsLine,
        required onWindow,
        required onKeyword,
      }) async {
        spotter = _FakeSpotter(onWindow: onWindow, onKeyword: onKeyword);
        return spotter;
      },
    );

    await listener.start();
    await spotter!.onWindow(Uint8List(16000 * 2 * 3));

    expect(executed, isEmpty);
    expect(refused, hasLength(1));
    expect(listener.gate.phase, WakeGatePhase.rejected);
  });

  test('a missing model starts nothing: no spotter, no capture tap', () async {
    var opened = 0;
    final listener = WakeKwsListener(
      gate: _gate(),
      modelDirectory: () async => throw StateError('kws model not downloaded'),
      openSpotter: ({
        required modelDir,
        required keywordsLine,
        required onWindow,
        required onKeyword,
      }) async {
        opened++;
        return null;
      },
    );

    expect(await listener.start(), isFalse);
    expect(opened, 0);
    expect(listener.listening, isFalse);
  });

  test('the switch off leaves the capture exactly as it was', () async {
    final taps = <void Function(List<int>)>[];
    var opened = 0;
    final runtime = WakeKwsRuntime(
      addTap: taps.add,
      removeTap: taps.remove,
      codec: () => BleAudioCodec.pcm16,
      isEnabled: () => false,
      buildListener: (gate) => WakeKwsListener(
        gate: gate,
        modelDirectory: () async => '/models/kws',
        openSpotter: ({
          required modelDir,
          required keywordsLine,
          required onWindow,
          required onKeyword,
        }) async {
          opened++;
          return _FakeSpotter(onWindow: onWindow, onKeyword: onKeyword);
        },
      ),
    );

    await runtime.sync();

    expect(taps, isEmpty);
    expect(opened, 0);
    expect(runtime.listening, isFalse);
  });

  test('the runtime installs the capture tap while the wake word is on', () async {
    final taps = <void Function(List<int>)>[];
    final runtime = WakeKwsRuntime(
      addTap: taps.add,
      removeTap: taps.remove,
      codec: () => BleAudioCodec.pcm16,
      isEnabled: () => true,
      buildListener: (gate) => WakeKwsListener(
        gate: gate,
        modelDirectory: () async => '/models/kws',
        openSpotter: ({
          required modelDir,
          required keywordsLine,
          required onWindow,
          required onKeyword,
        }) async =>
            _FakeSpotter(onWindow: onWindow, onKeyword: onKeyword),
      ),
    );

    await runtime.sync();
    expect(taps, hasLength(1));
    expect(runtime.listening, isTrue);

    await runtime.disable();
    expect(taps, isEmpty);
    expect(runtime.listening, isFalse);
  });
}
