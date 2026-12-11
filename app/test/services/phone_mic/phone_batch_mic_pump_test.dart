import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/backend/schema/geolocation.dart';
import 'package:omi/gen/phone_mic_pigeon.g.dart';
import 'package:omi/services/phone_mic/phone_batch_mic_pump.dart';
import 'package:omi/services/phone_mic/phone_mic_location.dart';
import 'package:omi/services/sockets/listen_client_state.dart';
import 'package:omi/services/wals/mobile_batch_buffer.dart';
import 'package:omi/services/wals/mobile_batch_vad.dart';
import 'package:omi/services/wals/mobile_standard_batch.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omi/services/wals/wal.dart';

class FakeVad implements MobileBatchVad {
  @override
  Future<double> probability(List<int> opus) async => 0;

  @override
  Future<void> close() async {}
}

class RecordingHostApi extends PhoneMicHostApi {
  final List<PhoneMicCaptureMode> modes = [];
  final List<bool> headsetFlags = [];

  @override
  Future<void> start(PhoneMicCaptureMode mode, int sessionId, bool useHeadsetMic) async {
    modes.add(mode);
    headsetFlags.add(useHeadsetMic);
  }

  @override
  Future<void> stop() async {}

  @override
  Future<bool> isRecording() async => false;
}

/// Native whose stop() is held open until the test releases it, so a newer
/// start() can land while the previous stop() is still in flight — the shape of
/// the settings switch being turned off and straight back on.
class GatedStopHostApi extends RecordingHostApi {
  final Completer<void> _stopGate = Completer<void>();

  void releaseStop() => _stopGate.complete();

  @override
  Future<void> stop() => _stopGate.future;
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
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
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
    expect(host.headsetFlags, [isTrue], reason: 'the default records through a connected Bluetooth headset mic');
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

  test('D-B5-1: frames keep flowing when the switch is turned off and back on mid-stop', () async {
    // The settings path fires pump.stop() without awaiting it, so the native
    // stop is still draining when a fresh toggle-on calls start(). Serializing
    // the pump lifecycle on one chain guarantees the newer start is served
    // last, so the tail of the older stop can never clear the newer session's
    // encoder/recording id.
    final host = GatedStopHostApi();
    final ended = <String?>[];
    var encodeCalls = 0;
    final pump = newPump(
      encodeFrame: (samples) => Uint8List.fromList([++encodeCalls]),
      onCaptureEnded: ended.add,
      hostApi: host,
    );

    expect(await pump.start(), isTrue);
    final firstSession = pump.recordingSessionId;
    expect(firstSession, isNotNull);
    // Off (fire-and-forget), then on while the native stop is still draining.
    final stopFuture = pump.stop();
    final second = pump.start();
    await Future<void>.delayed(Duration.zero);
    expect(pump.isRunning, isFalse, reason: 'the off is in flight; the on is queued behind it');

    // The native stop drains; the queued on becomes the live session.
    host.releaseStop();
    await stopFuture;
    expect(await second, isTrue);
    expect(pump.isRunning, isTrue);
    final liveSession = pump.recordingSessionId;
    expect(liveSession, isNotNull);
    expect(liveSession, isNot(firstSession), reason: 'a fresh recording id, not the dead one');

    // The second native start minted session id 2; its frames route and journal.
    pump.onAudioFrame(Uint8List.fromList(List.filled(640, 1)), 2);
    await pump.pendingDrain;
    await pump.stop();
    expect(ended, contains(liveSession), reason: 'the on recording end is announced');
    await buffer.pending;
    expect(published, hasLength(1), reason: 'only the on recording wrote frames');
    expect(published.single.recordingSessionId, liveSession);
    expect(readFrames(File('${directory.path}/${published.single.filePath}')), [
      [1],
    ]);
  });

  test('D-B5-1: every on after repeated off/on toggles journals, without a restart', () async {
    // The real switch can be flipped off and on many times. Each on must come
    // up as a working session that routes frames to the journal; no cycle may
    // leave the pump "running" with a dead recording id.
    final ended = <String?>[];
    var encodeCalls = 0;
    final pump = newPump(
      encodeFrame: (samples) => Uint8List.fromList([++encodeCalls]),
      onCaptureEnded: ended.add,
    );

    for (var cycle = 0; cycle < 4; cycle++) {
      expect(await pump.start(), isTrue, reason: 'cycle $cycle on starts');
      expect(pump.isRunning, isTrue);
      final recordingSessionId = pump.recordingSessionId;
      expect(recordingSessionId, isNotNull, reason: 'cycle $cycle has a recording id');
      // Native session id increments per start(), starting at 1.
      pump.onAudioFrame(Uint8List.fromList(List.filled(640, cycle + 1)), cycle + 1);
      await pump.pendingDrain;
      await pump.stop();
      expect(pump.isRunning, isFalse);
      expect(pump.recordingSessionId, isNull);
      expect(ended, contains(recordingSessionId), reason: 'cycle $cycle end is announced');
    }

    await buffer.pending;
    expect(published, hasLength(4), reason: 'one sealed recording per on cycle');
    for (var cycle = 0; cycle < 4; cycle++) {
      expect(
          readFrames(File('${directory.path}/${published[cycle].filePath}')),
          [
            [cycle + 1]
          ],
          reason: 'cycle $cycle journaled its frame');
    }
  });

  test('D-B6-5: a start queued behind an off is a no-op; only an on restarts native', () async {
    // Turning the switch off latches the pump disabled; a start that was already
    // queued (a headset re-arm `stop(); start();`, a late boot start) must not
    // re-arm the native recorder behind the user's off.
    final host = GatedStopHostApi();
    final pump = newPump(
      encodeFrame: (samples) => Uint8List.fromList([samples.length & 0xFF]),
      onCaptureEnded: (_) {},
      hostApi: host,
    );

    expect(await pump.start(), isTrue, reason: 'on enables and starts');
    final firstModes = host.modes.length;

    // The user flips off: the settings path calls disable() then a draining stop.
    pump.disable();
    final stopFuture = pump.stop();
    // A queued on (headset re-arm or similar) lands while the off is draining.
    final queuedStart = pump.start();
    await Future<void>.delayed(Duration.zero);
    expect(pump.isRunning, isFalse);

    // The native stop settles; the queued start must have been refused.
    host.releaseStop();
    await stopFuture;
    expect(await queuedStart, isFalse, reason: 'an off keeps a queued on from starting');
    expect(pump.isRunning, isFalse);
    expect(host.modes.length, firstModes, reason: 'the native recorder was not re-armed');

    // Only a fresh enable turns it back on.
    pump.enable();
    expect(await pump.start(), isTrue);
    expect(pump.isRunning, isTrue);
    expect(host.modes.length, firstModes + 1);
  });

  test('D-B6-4: the first start yields to the event loop so incoming handlers settle', () async {
    // Before the fix, the very first start in a fresh process raced the
    // PhoneMicFlutterApi message-handler registration: it called _hostApi.start
    // on the first available turn, and a native frame landing before Dart bound
    // its handlers was dropped, so the pump never learned it was running. The
    // fix yields one event-loop turn before the native start.
    final ended = <String?>[];
    var encodeCalls = 0;
    final pump = newPump(
      encodeFrame: (samples) => Uint8List.fromList([++encodeCalls]),
      onCaptureEnded: ended.add,
    );

    expect(await pump.start(), isTrue, reason: 'the first-ever start still starts');
    // First start mints native session id 1; a frame on that id that would have
    // raced the handler binding now routes and journals.
    pump.onAudioFrame(Uint8List.fromList(List.filled(640, 9)), 1);
    await pump.pendingDrain;
    final liveSession = pump.recordingSessionId;
    expect(liveSession, isNotNull);
    await pump.stop();
    await buffer.pending;
    expect(published, hasLength(1));
    expect(published.single.recordingSessionId, liveSession);
    expect(readFrames(File('${directory.path}/${published.single.filePath}')), hasLength(1),
        reason: 'the first-start frame routed and journaled');
  });

  test('X3: a recording with a place journals it onto the sealed WAL', () async {
    final ended = <String?>[];
    final now = DateTime.utc(2026, 12, 11, 10);
    final want = Geolocation(
      latitude: 30.5728,
      longitude: 104.0668,
      accuracy: 10,
      time: now,
      captureSource: 'current_position',
    );
    final pump = PhoneBatchMicPump(
      lane: lane,
      onCaptureEnded: ended.add,
      hostApi: RecordingHostApi(),
      registerFlutterApi: false,
      isAndroidPlatform: () => true,
      microphonePermission: () async => true,
      encodeFrame: (samples) => Uint8List.fromList([1]),
      location: PhoneMicLocation.reads(() async => want, now: () => now),
    );
    await pump.start();
    // Let the async location resolve onto the pump before the (single) frame
    // journals, so the WAL is stamped at creation.
    await Future<void>.delayed(Duration.zero);
    pump.onAudioFrame(Uint8List.fromList(List.filled(640, 1)), 1);
    await pump.stop();
    await buffer.pending;
    expect(published, hasLength(1));
    final wal = published.single;
    expect(wal.geolocation?.latitude, 30.5728);
    expect(wal.geolocation?.longitude, 104.0668);
    expect(wal.geolocation?.time, now);
    expect(wal.geolocation?.captureSource, 'current_position');
  });

  test('X3: no location leaves the WAL empty but the recording completes', () async {
    final pump = PhoneBatchMicPump(
      lane: lane,
      onCaptureEnded: (_) {},
      hostApi: RecordingHostApi(),
      registerFlutterApi: false,
      isAndroidPlatform: () => true,
      microphonePermission: () async => true,
      encodeFrame: (samples) => Uint8List.fromList([1]),
      location: PhoneMicLocation.reads(() async => null, now: () => DateTime.utc(2026, 12, 11)),
    );
    await pump.start();
    pump.onAudioFrame(Uint8List.fromList(List.filled(640, 1)), 1);
    await pump.stop();
    await buffer.pending;
    expect(published, hasLength(1), reason: 'recording still finishes');
    expect(published.single.geolocation, isNull);
  });
}
