import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/gen/phone_mic_pigeon.g.dart';
import 'package:omi/services/phone_mic/phone_batch_mic_pump.dart';
import 'package:omi/services/sockets/listen_client_state.dart';
import 'package:omi/services/wals/mobile_batch_buffer.dart';
import 'package:omi/services/wals/mobile_batch_vad.dart';
import 'package:omi/services/wals/mobile_standard_batch.dart';
import 'package:omi/services/wals/wal.dart';

class FakeVad implements MobileBatchVad {
  @override
  Future<double> probability(List<int> opus) async => 0;

  @override
  Future<void> close() async {}
}

class RecordingHostApi extends PhoneMicHostApi {
  final List<PhoneMicCaptureMode> modes = [];

  @override
  Future<void> start(PhoneMicCaptureMode mode, int sessionId) async => modes.add(mode);

  @override
  Future<void> stop() async {}

  @override
  Future<bool> isRecording() async => false;
}

List<List<int>> readFrames(File file) {
  final bytes = file.readAsBytesSync();
  final result = <List<int>>[];
  var offset = 0;
  while (offset < bytes.length) {
    final length = ByteData.sublistView(bytes).getUint32(offset, Endian.little);
    result.add(bytes.sublist(offset + 4, offset + 4 + length));
    offset += 4 + length;
  }
  return result;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late MobileBatchBuffer buffer;
  late MobileStandardBatch lane;
  late List<Wal> published;
  final state = ListenClientState.instance;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('phone_batch_mic_pump_');
    published = [];
    buffer = MobileBatchBuffer(directory: directory, publish: (wal) async => published.add(wal));
    state.resetForTest();
    lane = MobileStandardBatch(
      buffer: buffer,
      loadVad: () async => FakeVad(),
      freeDiskBytes: () async => 1 << 40,
      visibility: state,
      ownerUid: () => 'owner',
      now: DateTime.now,
    );
  });

  tearDown(() async {
    await lane.close();
    await directory.delete(recursive: true);
  });

  PhoneBatchMicPump newPump({
    required Uint8List Function(Int16List samples) encodeFrame,
    required void Function(String recordingSessionId) onCaptureEnded,
    RecordingHostApi? hostApi,
  }) =>
      PhoneBatchMicPump(
        lane: lane,
        onCaptureEnded: onCaptureEnded,
        hostApi: hostApi ?? RecordingHostApi(),
        registerFlutterApi: false,
        isAndroidPlatform: () => true,
        microphonePermission: () async => true,
        encodeFrame: encodeFrame,
      );

  test('splitPcmFrames aligns 320-sample frames and carries partial bytes across arrivals', () {
    // 1500 bytes = 2 whole frames (1280) + 220 remainder.
    final first = PhoneBatchMicPump.splitPcmFrames(Uint8List.fromList(List.filled(1500, 3)));
    expect(first.frames, hasLength(2));
    expect(first.frames.every((frame) => frame.length == 640), isTrue);
    expect(first.remainder, Uint8List.fromList(List.filled(220, 3)));

    // The carried 220 bytes complete a frame with the next 640-byte arrival.
    final merged = Uint8List.fromList([...first.remainder, ...List.filled(640, 4)]);
    final second = PhoneBatchMicPump.splitPcmFrames(merged);
    expect(second.frames, hasLength(1));
    expect(second.frames.single, Uint8List.fromList([...List.filled(220, 3), ...List.filled(420, 4)]));
    expect(second.remainder, Uint8List.fromList(List.filled(220, 4)));
  });

  test('onAudioFrame journals one encoded opusFS320 frame per 320 samples and stop seals', () async {
    var encodeCalls = 0;
    final ended = <String?>[];
    final host = RecordingHostApi();
    final pump = newPump(
      encodeFrame: (samples) {
        expect(samples.length, 320, reason: 'every routed group is exactly one opus frame');
        return Uint8List.fromList([++encodeCalls]);
      },
      onCaptureEnded: ended.add,
      hostApi: host,
    );

    expect(await pump.start(), isTrue);
    expect(host.modes, [PhoneMicCaptureMode.stream], reason: 'plain recording streams PCM to Dart');
    expect(pump.isRunning, isTrue);
    // Uneven native chunk sizes: 700 samples then 300 samples = 1000 samples.
    pump.onAudioFrame(Uint8List.fromList(List.filled(1400, 1)), 1);
    pump.onAudioFrame(Uint8List.fromList(List.filled(600, 2)), 1);
    // A stale-session frame is dropped.
    pump.onAudioFrame(Uint8List.fromList(List.filled(640, 9)), 99);

    final recordingSessionId = pump.recordingSessionId;
    expect(recordingSessionId, isNotNull);
    await pump.stop();
    expect(pump.isRunning, isFalse);
    expect(ended, [recordingSessionId]);

    await buffer.pending;
    expect(published, hasLength(1), reason: 'stop seals the open batch file');
    expect(published.single.recordingSessionId, recordingSessionId);
    expect(published.single.codec, BleAudioCodec.opusFS320);
    // 1000 samples = 3 whole frames; the trailing 40 samples cannot form one.
    expect(readFrames(File('${directory.path}/${published.single.filePath}')), [
      [1],
      [2],
      [3]
    ]);
  });

  test('stop without a session is a no-op that never routes', () async {
    var encodeCalls = 0;
    final ended = <String?>[];
    final pump = newPump(
      encodeFrame: (samples) {
        encodeCalls++;
        return Uint8List(0);
      },
      onCaptureEnded: ended.add,
    );
    await pump.stop();
    pump.onAudioFrame(Uint8List.fromList(List.filled(640, 1)), 1);
    await pump.stop();
    expect(encodeCalls, 0);
    expect(ended, isEmpty);
  });

  /// A lane whose disk admission is off refuses every frame (nothing else
  /// about it changes), which is the shape of a stall-driven warm-up.
  Future<({MobileStandardBatch lane, PhoneBatchMicPump pump, List<Wal> published, void Function(bool ok) disk})>
      refusedLanePump(Uint8List Function(Int16List samples) encodeFrame) async {
    final held = <Wal>[];
    var diskOk = false;
    final lane = MobileStandardBatch(
      buffer: MobileBatchBuffer(directory: directory, publish: (wal) async => held.add(wal)),
      loadVad: () async => FakeVad(),
      freeDiskBytes: () async => diskOk ? 1 << 40 : 1024,
      visibility: state,
      ownerUid: () => 'owner',
      now: DateTime.now,
    );
    final pump = PhoneBatchMicPump(
      lane: lane,
      onCaptureEnded: (_) {},
      hostApi: RecordingHostApi(),
      registerFlutterApi: false,
      isAndroidPlatform: () => true,
      microphonePermission: () async => true,
      encodeFrame: encodeFrame,
    );
    expect(await pump.start(), isTrue);
    return (lane: lane, pump: pump, published: held, disk: (ok) => diskOk = ok);
  }

  List<List<int>> framesOf(List<Wal> wals) => [
        for (final wal in wals) ...readFrames(File('${directory.path}/${wal.filePath}')),
      ];

  test('frames the lane refuses are held and journaled in order once it recovers', () async {
    var encodeCalls = 0;
    final rig = await refusedLanePump((samples) => Uint8List.fromList([++encodeCalls]));
    for (var i = 0; i < 3; i++) {
      rig.pump.onAudioFrame(Uint8List.fromList(List.filled(640, 1)), 1);
    }
    await rig.pump.pendingDrain;
    expect(rig.published, isEmpty, reason: 'nothing journaled while the lane refuses');
    expect(encodeCalls, 3);

    // The lane can journal again; the drain is paced to retry every 500ms,
    // so the next frame after that gap flushes everything, oldest first.
    rig.disk(true);
    await Future<void>.delayed(const Duration(milliseconds: 650));
    rig.pump.onAudioFrame(Uint8List.fromList(List.filled(640, 2)), 1);
    await rig.pump.pendingDrain;
    await rig.pump.stop();
    await rig.lane.close();
    expect(
        framesOf(rig.published),
        [
          [1],
          [2],
          [3],
          [4],
        ],
        reason: 'no frame lost, none reordered');
  });

  test('stop journals held frames before it seals, under the ended recording', () async {
    var encodeCalls = 0;
    final rig = await refusedLanePump((samples) => Uint8List.fromList([++encodeCalls]));
    rig.pump.onAudioFrame(Uint8List.fromList(List.filled(640, 1)), 1);
    rig.pump.onAudioFrame(Uint8List.fromList(List.filled(640, 1)), 1);
    await rig.pump.pendingDrain;
    rig.disk(true);
    final recordingSessionId = rig.pump.recordingSessionId;
    await rig.pump.stop();
    await rig.lane.close();
    expect(framesOf(rig.published), [
      [1],
      [2],
    ]);
    expect(rig.published.every((w) => w.recordingSessionId == recordingSessionId), isTrue);
  });

  test('a lane that never recovers drops held frames at stop instead of hanging it', () async {
    var encodeCalls = 0;
    final rig = await refusedLanePump((samples) => Uint8List.fromList([++encodeCalls]));
    rig.pump.onAudioFrame(Uint8List.fromList(List.filled(640, 1)), 1);
    rig.pump.onAudioFrame(Uint8List.fromList(List.filled(640, 1)), 1);
    await rig.pump.pendingDrain;
    await rig.pump.stop().timeout(const Duration(seconds: 5), onTimeout: () => fail('stop hung'));
    await rig.lane.close();
    expect(rig.pump.isRunning, isFalse);
    expect(framesOf(rig.published), isEmpty);
  });
}
