import 'dart:io';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/backend/schema/geolocation.dart';
import 'package:omi/backend/schema/structured.dart';
import 'package:omi/backend/schema/transcript_segment.dart';
import 'package:omi/services/on_device/asr_model_catalog.dart';
import 'package:omi/services/on_device/on_device_engine.dart';
import 'package:omi/services/on_device/on_device_model.dart';
import 'package:omi/services/on_device/on_device_runner.dart';
import 'package:omi/services/on_device/on_device_projection.dart';
import 'package:omi/services/on_device/on_device_provenance.dart';
import 'package:omi/services/on_device/on_device_settings.dart';
import 'package:omi/services/on_device/on_device_transcription_controller.dart';
import 'package:omi/services/on_device/phone_power_source.dart';
import 'package:omi/services/on_device/sherpa_on_device_model.dart';
import 'package:omi/services/wals/live_wal_receipt.dart';
import 'package:omi/services/wals/local_wal_sync.dart';
import 'package:omi/services/wals/wal.dart';
import 'package:omi/services/wals/wal_interfaces.dart';

import '../support/on_device_fakes.dart';

import 'package:omi/utils/analytics/analytics_manager.dart';
import 'package:omi/utils/analytics/registry/events.g.dart';
import 'package:omi/utils/wal_file_manager.dart';

class _Listener implements IWalSyncListener {
  @override
  void onWalUpdated() {}
  @override
  void onWalSynced(Wal wal, {ServerConversation? conversation}) {}
}

/// Reports charging; runs [onRead] first, so a test can act between the runner's model check and
/// the group's model open (the controller reads power in between).
class _PowerHook implements PhonePowerSource {
  _PowerHook(this.onRead);
  final void Function() onRead;
  @override
  Future<PhonePowerState> read() async {
    onRead();
    return const PhonePowerState(isCharging: true, batteryPercent: 90);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('omi-overflow-test-');
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => directory.path,
    );
  });
  tearDown(() async {
    AnalyticsManager.resetForTesting();
    await directory.delete(recursive: true);
  });

  test('engine selection gates OS and language; Android stays whisper', () {
    OnDeviceEngine select(
      int version, {
      bool supported = true,
      bool english = true,
    }) =>
        selectOnDeviceEngine(
          ios: true,
          iosMajor: version,
          appleLocaleSupported: supported,
          english: english,
        );
    expect(select(26), OnDeviceEngine.speechAnalyzer);
    expect(select(25), OnDeviceEngine.parakeetV2);
    expect(select(17), OnDeviceEngine.parakeetV2);
    expect(select(16), OnDeviceEngine.sfSpeech);
    expect(
      select(26, supported: false, english: false),
      OnDeviceEngine.sfSpeech,
    );
    expect(
      selectOnDeviceEngine(
        ios: false,
        iosMajor: 0,
        appleLocaleSupported: false,
        english: true,
      ),
      OnDeviceEngine.whisperTiny,
    );
  });

  Future<File> recording({int frames = 6100, bool truncated = false}) async {
    final builder = BytesBuilder();
    for (var i = 0; i < frames; i++) {
      final header = ByteData(4)..setUint32(0, 320, Endian.little);
      builder.add(header.buffer.asUint8List());
      builder.add(Uint8List(320));
    }
    if (truncated) builder.add([5, 0]);
    return File('${directory.path}/synthetic.bin')..writeAsBytesSync(builder.takeBytes());
  }

  test('WAL read is bounded at 30s and rejects truncated custody', () async {
    final file = await recording();
    final counts = await readOnDeviceChunks(
      file,
      100,
    ).map((c) => c.length).toList();
    expect(counts, [3000, 3000, 100]);
    final broken = await recording(frames: 1, truncated: true);
    await expectLater(
      readOnDeviceChunks(broken, 100).toList(),
      throwsFormatException,
    );
  });

  test('phone-only WALs cannot enter an automatic upload, including flag-off recovery', () {
    final wal = Wal(
      timerStart: 100,
      codec: BleAudioCodec.pcm16,
      seconds: 30,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      onDeviceOnly: true,
    );
    expect(isAutoUploadEligible(wal), isFalse);
    final restored = Wal.fromJson(wal.toJson());
    expect(restored.onDeviceOnly, isTrue);
    expect(isAutoUploadEligible(restored), isFalse);
  });

  test('runner commits a transcript-only conversation and retries safely across runs', () async {
    await recording();
    final wal = Wal(
      timerStart: 1700000000,
      codec: BleAudioCodec.pcm16,
      seconds: 61,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'synthetic.bin',
      onDeviceOnly: true,
    );
    final persisted = <Map<String, dynamic>>[];
    final sync = LocalWalSyncImpl(
      _Listener(),
      persistWals: (wals) async {
        persisted.add(wals.first.toJson());
      },
    );
    sync.testWals = [wal];
    final controller = OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(),
      power: FakePhonePowerSource(),
    );
    controller.debugActivate(
      settings: const OnDeviceSettings(
        enabled: true,
        keepEverythingOnDevice: true,
      ),
    );
    var calls = 0;
    final rows = <ServerConversation>[];
    final usage = <RegisteredEvent>[];
    final runner = OnDeviceRunner(
      sync: sync,
      controller: controller,
      publish: rows.add,
      emitUsage: usage.add,
      transcribeChunk: (bytes, language) async {
        calls++;
        final duration = (bytes.length - 44) / 32000;
        expect(duration, lessThanOrEqualTo(30));
        return OnDeviceBatchResult(
          engine: 'synthetic',
          text: 'A synthetic test sentence.',
          words: [OnDeviceWord('A synthetic test sentence.', 0, duration)],
        );
      },
    );
    await runner.run();
    expect(calls, 0); // Charging is the default.
    await runner.run(transcribeNow: true);
    expect(calls, 3);
    expect(rows, hasLength(1));
    expect(persisted, isNotEmpty);
    expect(rows.single.transcriptSegments.map((s) => s.start), [0, 30, 60]);
    expect(
      OnDeviceProvenance.fromConversation(rows.single)?.summary,
      OnDeviceSummaryOrigin.none,
    );
    expect(usage, hasLength(1));
    expect(usage.single.properties, {
      'route': 'offline_batch',
      'audio_ms': 61000,
      'segment_count': 3,
    });
    await runner.run(transcribeNow: true);
    expect(calls, 3);
    expect(rows, hasLength(1));
    expect(usage, hasLength(1));
    runner.dispose();
    controller.dispose();
  });

  test('a punctuation-only transcript publishes nothing and mints no conversation', () async {
    await recording();
    final wal = Wal(
      timerStart: 1700000000,
      codec: BleAudioCodec.pcm16,
      seconds: 61,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'synthetic.bin',
      onDeviceOnly: true,
    );
    final persisted = <Map<String, dynamic>>[];
    final sync = LocalWalSyncImpl(
      _Listener(),
      persistWals: (wals) async {
        persisted.add(wals.first.toJson());
      },
    );
    sync.testWals = [wal];
    final controller = OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(),
      power: FakePhonePowerSource(),
    );
    controller.debugActivate(
      settings: const OnDeviceSettings(
        enabled: true,
        keepEverythingOnDevice: true,
      ),
    );
    final rows = <ServerConversation>[];
    final runner = OnDeviceRunner(
      sync: sync,
      controller: controller,
      publish: rows.add,
      transcribeChunk: (bytes, language) async {
        final duration = (bytes.length - 44) / 32000;
        // Every word is punctuation: no content, so nothing may be published.
        return OnDeviceBatchResult(
          engine: 'synthetic',
          text: '。',
          words: [OnDeviceWord('。', 0, duration)],
        );
      },
    );
    await runner.run(transcribeNow: true);
    expect(runner.lastError, 'OnDeviceNoSpeech');
    expect(rows, isEmpty);
    expect(persisted, isEmpty);
    expect((await sync.getAllWals()).single.onDeviceConversation, isNull);
    runner.dispose();
    controller.dispose();
  });

  test('a 此手机 phone-mic WAL transcribes on the live recognizer with no charger and no sherpa model', () async {
    await recording();
    final wal = Wal(
      timerStart: 1700000000,
      codec: BleAudioCodec.pcm16,
      seconds: 61,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'synthetic.bin',
      device: 'omimobilebatchdeadbeef',
      onDeviceOnly: true,
      capturedOnDeviceOnly: true,
      geolocation: Geolocation(
        latitude: 30.5728,
        longitude: 104.0668,
        time: DateTime.utc(2026, 12, 11, 10),
        captureSource: 'current_position',
      ),
    );
    final sync = LocalWalSyncImpl(_Listener(), persistWals: (_) async {});
    sync.testWals = [wal];
    final controller = OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(),
      power: FakePhonePowerSource(),
    );
    // Overflow opt-in OFF and never charged: only the phone-mic consent lets it run.
    controller.debugActivate(settings: const OnDeviceSettings(enabled: false, keepEverythingOnDevice: true));
    final rows = <ServerConversation>[];
    var phoneMicCalls = 0;
    var sherpaOrChunkCalls = 0;
    final runner = OnDeviceRunner(
      sync: sync,
      controller: controller,
      publish: rows.add,
      cloudBaseUrl: 'http://127.0.0.1:1/',
      phoneMicTranscriber: (bytes, language) async {
        phoneMicCalls++;
        final duration = (bytes.length - 44) / 32000;
        return OnDeviceBatchResult(
            engine: 'sense_voice', text: '电话麦克风测试。', words: [OnDeviceWord('电话麦克风测试。', 0, duration)]);
      },
      transcribeChunk: (bytes, language) async {
        sherpaOrChunkCalls++;
        return const OnDeviceBatchResult(engine: 'x', text: 'x', words: [OnDeviceWord('x', 0, 1)]);
      },
      send: (request) async {
        if (request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          // Owner decision 2026-12-11: the phone-mic recording's place rides
          // in the from-segments body so the on-device conversation stores it.
          expect((body['geolocation'] as Map)['latitude'], 30.5728);
          expect((body['geolocation'] as Map)['longitude'], 104.0668);
          return http.Response(jsonEncode({'id': 'ondevice-phone-mic'}), 200);
        }
        final id = Uri.parse(request.url.toString()).pathSegments.last;
        // The real backend stores the from-segments place and returns it; the
        // mock echoes it back so the persisted conversation carries it too.
        return http.Response(
            jsonEncode(ServerConversation(
              id: id,
              createdAt: DateTime.utc(2026),
              structured: Structured('t', 'o'),
              geolocation: Geolocation(
                latitude: 30.5728,
                longitude: 104.0668,
                time: DateTime.utc(2026, 12, 11, 10),
                captureSource: 'current_position',
              ),
            ).toJson()),
            200);
      },
    );
    await runner.run(); // Not "transcribeNow", not charging: only phone-mic consent triggers it.
    expect(phoneMicCalls, greaterThan(0));
    expect(sherpaOrChunkCalls, 0, reason: 'phone-mic never uses the shared transcribeChunk/sherpa path');
    expect(rows, hasLength(1));
    expect(wal.onDeviceConversation, isNotNull);
    // The place survived the round trip onto the persisted conversation.
    expect(rows.single.geolocation?.latitude, 30.5728);
    runner.dispose();
    controller.dispose();
  });

  test('a 此手机 phone-mic WAL leaves miss once processed, and no-speech is terminal', () async {
    await recording(frames: 100);
    final spoke = Wal(
      timerStart: 1700000100,
      codec: BleAudioCodec.pcm16,
      seconds: 1,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'synthetic.bin',
      device: 'omimobilebatchaaaa',
      onDeviceOnly: true,
      capturedOnDeviceOnly: true,
    );
    final silent = Wal(
      timerStart: 1700000200,
      codec: BleAudioCodec.pcm16,
      seconds: 1,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'synthetic.bin',
      device: 'omimobilebatchbbbb',
      onDeviceOnly: true,
      capturedOnDeviceOnly: true,
    );
    final sync = LocalWalSyncImpl(_Listener(), persistWals: (_) async {});
    sync.testWals = [spoke, silent];
    final controller = OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(),
      power: FakePhonePowerSource(),
    );
    controller.debugActivate(settings: const OnDeviceSettings(enabled: false, keepEverythingOnDevice: true));
    final rows = <ServerConversation>[];
    var micCalls = 0;
    final runner = OnDeviceRunner(
      sync: sync,
      controller: controller,
      publish: rows.add,
      cloudBaseUrl: 'http://127.0.0.1:1/',
      // Groups run newest first: `silent` (later timerStart) first, then `spoke`. The first
      // call returns punctuation only (no speech); the second returns a real sentence.
      phoneMicTranscriber: (bytes, language) async {
        final duration = (bytes.length - 44) / 32000;
        final first = micCalls++ == 0;
        return first
            ? const OnDeviceBatchResult(engine: 'sense_voice', text: '。', words: [OnDeviceWord('。', 0, 1)])
            : OnDeviceBatchResult(engine: 'sense_voice', text: '电话测试。', words: [OnDeviceWord('电话测试。', 0, duration)]);
      },
      send: (request) async {
        if (request.method == 'POST') {
          return http.Response(jsonEncode({'id': 'ondevice-phone-mic'}), 200);
        }
        final id = Uri.parse(request.url.toString()).pathSegments.last;
        return http.Response(
            jsonEncode(
                ServerConversation(id: id, createdAt: DateTime.utc(2026), structured: Structured('t', 'o')).toJson()),
            200);
      },
    );
    addTearDown(runner.dispose);
    addTearDown(controller.dispose);
    await runner.run();
    // D-B5-2: no phone-mic WAL stays `miss` after the runner saw it.
    expect(sync.testWals.every((w) => w.status != WalStatus.miss), isTrue,
        reason: 'processed phone-mic WALs leave the miss sweep');
    // Speech produced a conversation; the silent clip left none, but both are closed.
    final withConversation = sync.testWals.where((w) => w.onDeviceConversation != null).toList();
    final noConversation = sync.testWals.where((w) => w.onDeviceConversation == null).toList();
    expect(withConversation, hasLength(1));
    expect(withConversation.single.status, WalStatus.synced);
    expect(noConversation, hasLength(1));
    expect(noConversation.single.status, WalStatus.synced);
    // Audio is never deleted by this state change.
    expect(await File('${directory.path}/synthetic.bin').exists(), isTrue);
    // A second run finds nothing pending and does not re-publish.
    final publishedSoFar = rows.length;
    await runner.run();
    expect(rows.length, publishedSoFar);
  });

  test('a phone-mic WAL whose audio file is gone leaves miss as corrupted (D-B6-8)', () async {
    // Only the second WAL has a file on disk; the first points at a name
    // nothing ever wrote. Before the fix the runner skipped the missing one
    // silently, so it stayed `miss` forever with retry_count 0.
    await recording(frames: 100);
    final gone = Wal(
      timerStart: 1700000400,
      codec: BleAudioCodec.pcm16,
      seconds: 1,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'never-written.bin',
      device: 'omimobilebatchdddd',
      onDeviceOnly: true,
      capturedOnDeviceOnly: true,
    );
    final intact = Wal(
      timerStart: 1700000500,
      codec: BleAudioCodec.pcm16,
      seconds: 1,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'synthetic.bin',
      device: 'omimobilebatcheeee',
      onDeviceOnly: true,
      capturedOnDeviceOnly: true,
    );
    final sync = LocalWalSyncImpl(_Listener(), persistWals: (_) async {});
    sync.testWals = [gone, intact];
    final controller = OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(),
      power: FakePhonePowerSource(),
    );
    controller.debugActivate(settings: const OnDeviceSettings(enabled: false, keepEverythingOnDevice: true));
    final runner = OnDeviceRunner(
      sync: sync,
      controller: controller,
      publish: (_) {},
      cloudBaseUrl: 'http://127.0.0.1:1/',
      phoneMicTranscriber: (bytes, language) async =>
          const OnDeviceBatchResult(engine: 'sense_voice', text: '电话测试。', words: [OnDeviceWord('电话测试。', 0, 1)]),
      send: (request) async {
        if (request.method == 'POST') {
          return http.Response(jsonEncode({'id': 'ondevice-phone-mic'}), 200);
        }
        final id = Uri.parse(request.url.toString()).pathSegments.last;
        return http.Response(
            jsonEncode(
                ServerConversation(id: id, createdAt: DateTime.utc(2026), structured: Structured('t', 'o')).toJson()),
            200);
      },
    );
    addTearDown(runner.dispose);
    addTearDown(controller.dispose);
    await runner.run();

    // The missing file is terminal and says why; nothing is deleted.
    expect(gone.status, WalStatus.corrupted, reason: 'a missing audio file is terminal, not pending');
    expect(gone.onDeviceUploadFailure, 'audio_missing');
    expect(sync.testWals, contains(gone), reason: 'the row is kept');
    // The intact WAL transcribes and is closed as synced, not corrupted.
    expect(intact.status, WalStatus.synced);
    expect(intact.onDeviceUploadFailure, isNull);
    // The intact file stays on disk; the missing one was never written.
    expect(await File('${directory.path}/synthetic.bin').exists(), isTrue);
  });

  test('a legacy miss WAL with a conversation but no audio file is closed as corrupted (D-B6b-8)', () async {
    // The 22 K40 rows were onDeviceOnly `miss` and never had their `.bin`; their
    // pending-queue filter (onDeviceConversation == null) skipped them, so they
    // stayed `miss`. Only the second WAL has a real file; the first points at a
    // name nothing ever wrote. Both already carry a conversation.
    await recording(frames: 100);
    final goneWithConv = Wal(
      timerStart: 1700000600,
      codec: BleAudioCodec.pcm16,
      seconds: 1,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'never-gone-written.bin',
      device: 'omimobilebatchffff',
      onDeviceOnly: true,
      capturedOnDeviceOnly: true,
      onDeviceConversation:
          ServerConversation(id: 'gone', createdAt: DateTime.utc(2026), structured: Structured('t', 'o')).toJson(),
    );
    final goneNoConv = Wal(
      timerStart: 1700000700,
      codec: BleAudioCodec.pcm16,
      seconds: 1,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'never-gone2-written.bin',
      device: 'omimobilebatch1111',
      onDeviceOnly: true,
      capturedOnDeviceOnly: true,
    );
    final intactWithConv = Wal(
      timerStart: 1700000800,
      codec: BleAudioCodec.pcm16,
      seconds: 1,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'synthetic.bin',
      device: 'omimobilebatch2222',
      onDeviceOnly: true,
      capturedOnDeviceOnly: true,
      onDeviceConversation:
          ServerConversation(id: 'intact', createdAt: DateTime.utc(2026), structured: Structured('t', 'o')).toJson(),
    );
    final sync = LocalWalSyncImpl(_Listener(), persistWals: (_) async {});
    sync.testWals = [goneWithConv, goneNoConv, intactWithConv];
    final controller = OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(),
      power: FakePhonePowerSource(),
    );
    controller.debugActivate(settings: const OnDeviceSettings(enabled: false, keepEverythingOnDevice: true));
    final rows = <ServerConversation>[];
    final runner = OnDeviceRunner(
      sync: sync,
      controller: controller,
      publish: rows.add,
      cloudBaseUrl: 'http://127.0.0.1:1/',
      phoneMicTranscriber: (bytes, language) async =>
          const OnDeviceBatchResult(engine: 'sense_voice', text: '电话测试。', words: [OnDeviceWord('电话测试。', 0, 1)]),
      send: (request) async {
        if (request.method == 'POST') {
          return http.Response(jsonEncode({'id': 'ondevice-phone-mic'}), 200);
        }
        final id = Uri.parse(request.url.toString()).pathSegments.last;
        return http.Response(
            jsonEncode(
                ServerConversation(id: id, createdAt: DateTime.utc(2026), structured: Structured('t', 'o')).toJson()),
            200);
      },
    );
    addTearDown(runner.dispose);
    addTearDown(controller.dispose);
    await runner.run();

    // The missing-file rows close as corrupted with the reason, conversation or not.
    expect(goneWithConv.status, WalStatus.corrupted, reason: 'missing audio with a conversation is still terminal');
    expect(goneWithConv.onDeviceUploadFailure, 'audio_missing');
    expect(sync.testWals, contains(goneWithConv), reason: 'the row is kept');
    expect(goneNoConv.status, WalStatus.corrupted);
    expect(goneNoConv.onDeviceUploadFailure, 'audio_missing');
    // A WAL whose audio is still on disk is untouched, whatever its conversation state.
    expect(intactWithConv.status, WalStatus.miss);
    expect(intactWithConv.onDeviceUploadFailure, isNull);
    expect(await File('${directory.path}/synthetic.bin').exists(), isTrue);
  });

  test('a phone-mic WAL with no wired recognizer and no sherpa model is terminal (D-B6c-2)', () async {
    // The background worker used to build the runner without a phone-mic
    // transcriber; a phone-mic WAL then fell to the sherpa path, whose model is
    // not on the phone, and `openEngine` returned null — the group was silently
    // skipped and sat `miss` while the worker retried forever. That is terminal:
    // the row names why and the audio stays.
    await recording(frames: 100);
    final wal = Wal(
      timerStart: 1700000900,
      codec: BleAudioCodec.pcm16,
      seconds: 1,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'synthetic.bin',
      device: 'omimobilebatch9999',
      onDeviceOnly: true,
      capturedOnDeviceOnly: true,
    );
    final sync = LocalWalSyncImpl(_Listener(), persistWals: (_) async {});
    sync.testWals = [wal];
    final controller = OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(),
      power: FakePhonePowerSource(),
    );
    controller.debugActivate(settings: const OnDeviceSettings(enabled: false, keepEverythingOnDevice: true));
    final runner = OnDeviceRunner(
      sync: sync,
      controller: controller,
      publish: (_) {},
      // No phoneMicTranscriber and FakeOnDeviceModel is not sherpa: no engine here.
    );
    addTearDown(runner.dispose);
    addTearDown(controller.dispose);
    await runner.run();
    expect(wal.status, WalStatus.unsupportedAudio, reason: 'no engine means terminal, not endless miss');
    expect(wal.onDeviceUploadFailure, 'no_recognizer');
    expect(sync.testWals, contains(wal), reason: 'the row and its audio are kept');
    expect(await File('${directory.path}/synthetic.bin').exists(), isTrue);
  });

  test('an un-transcribable phone-mic WAL keeps retrying (not terminal) across runs', () async {
    await recording(frames: 100);
    final wal = Wal(
      timerStart: 1700000300,
      codec: BleAudioCodec.pcm16,
      seconds: 1,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'synthetic.bin',
      device: 'omimobilebatchcccc',
      onDeviceOnly: true,
      capturedOnDeviceOnly: true,
    );
    final sync = LocalWalSyncImpl(_Listener(), persistWals: (_) async {});
    sync.testWals = [wal];
    final controller = OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(),
      power: FakePhonePowerSource(),
    );
    controller.debugActivate(settings: const OnDeviceSettings(enabled: false, keepEverythingOnDevice: true));
    var calls = 0;
    final runner = OnDeviceRunner(
      sync: sync,
      controller: controller,
      publish: (_) {},
      // The recognizer itself fails (unavailable), not "no speech": the WAL must stay pending.
      phoneMicTranscriber: (_, __) async {
        calls++;
        throw const FormatException('unreadable audio');
      },
    );
    addTearDown(runner.dispose);
    addTearDown(controller.dispose);
    await runner.run();
    expect(calls, greaterThan(0));
    expect(wal.status, WalStatus.miss, reason: 'a real failure is not the same as confirmed silence');
    expect(wal.onDeviceConversation, isNull);
  });

  test('account change during inference cannot commit or publish', () async {
    await recording(frames: 100);
    final wal = Wal(
      timerStart: 1700000000,
      codec: BleAudioCodec.pcm16,
      seconds: 1,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'synthetic.bin',
      onDeviceOnly: true,
    );
    var persists = 0;
    final sync = LocalWalSyncImpl(
      _Listener(),
      persistWals: (_) async {
        persists++;
      },
    );
    sync.testWals = [wal];
    final controller = OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(),
      power: FakePhonePowerSource(),
    );
    controller.debugActivate(
      settings: const OnDeviceSettings(
        enabled: true,
        keepEverythingOnDevice: true,
      ),
    );
    final rows = <ServerConversation>[];
    final runner = OnDeviceRunner(
      sync: sync,
      controller: controller,
      publish: rows.add,
      transcribeChunk: (_, __) async {
        sync.clearUserData();
        return const OnDeviceBatchResult(
          engine: 'synthetic',
          text: 'Test.',
          words: [OnDeviceWord('Test.', 0, 1)],
        );
      },
    );
    await runner.run(transcribeNow: true);
    expect(persists, 0);
    expect(rows, isEmpty);
    expect(wal.onDeviceConversation, isNull);
    runner.dispose();
    controller.dispose();
  });

  test('cloud summaries send transcript text, preserve provenance and retry failed ingestion', () async {
    await recording(frames: 100);
    final wal = Wal(
      timerStart: 1700000000,
      codec: BleAudioCodec.pcm16,
      seconds: 1,
      status: WalStatus.miss,
      storage: WalStorage.disk,
      filePath: 'synthetic.bin',
      onDeviceOnly: true,
    );
    final sync = LocalWalSyncImpl(_Listener(), persistWals: (_) async {});
    sync.testWals = [wal];
    final controller = OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(),
      power: FakePhonePowerSource(),
    );
    controller.debugActivate();
    final rows = <ServerConversation>[];
    var unavailable = true;
    final requests = <String>[];
    final cloud = ServerConversation(
      id: 'cloud-synthetic',
      createdAt: DateTime.utc(2026),
      structured: Structured('Synthetic title', 'Synthetic cloud overview'),
      transcriptSegments: [
        TranscriptSegment(
          id: '1',
          text: 'A synthetic test.',
          speaker: 'SPEAKER_00',
          isUser: false,
          personId: null,
          start: 0,
          end: 1,
          translations: const [],
          sttProvider: 'on_device:synthetic',
        ),
      ],
    );
    final runner = OnDeviceRunner(
      sync: sync,
      controller: controller,
      publish: rows.add,
      cloudBaseUrl: 'http://127.0.0.1:1/',
      transcribeChunk: (_, __) async => const OnDeviceBatchResult(
        engine: 'synthetic',
        text: 'A synthetic test.',
        words: [OnDeviceWord('A synthetic test.', 0, 1)],
      ),
      send: (request) async {
        requests.add(request.method);
        if (unavailable) return http.Response('', 503);
        if (request.method == 'POST') {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['client_session_id'], startsWith('ondevice-'));
          expect(
            body['transcript_segments'][0]['stt_provider'],
            'on_device:synthetic',
          );
          expect(body.containsKey('audio'), isFalse);
          return http.Response(jsonEncode({'id': cloud.id}), 200);
        }
        return http.Response(jsonEncode(cloud.toJson()), 200);
      },
    );
    await runner.run(transcribeNow: true);
    expect(wal.onDeviceConversation, isNull);
    expect(rows, isEmpty);
    expect(controller.lastRunFailed, isTrue);
    unavailable = false;
    await runner.run(transcribeNow: true);
    expect(requests, ['POST', 'POST', 'GET']);
    expect(rows, hasLength(1));
    expect(
      OnDeviceProvenance.fromConversation(rows.single)?.summary,
      OnDeviceSummaryOrigin.cloud,
    );
    expect(controller.lastRunFailed, isFalse);
    runner.dispose();
    controller.dispose();
  });

  for (final count in [10, 501]) {
    test(
      'disabled continuation terminalizes prepared input once without speech or upload ($count)',
      () async {
        final file = await recording(frames: 100);
        // The shape the retired continuation export persisted in the WAL index.
        final prepared = {
          'segments': List.generate(
            count,
            (i) => TranscriptSegment(
              id: '$i',
              text: 'synthetic',
              speaker: 'SPEAKER_00',
              isUser: false,
              personId: null,
              translations: const [],
              start: i.toDouble(),
              end: i + .5,
            ).toJson(),
          ),
          'duration': count.toDouble(),
          'language': 'en',
          'engine': 'synthetic',
        };
        final wal = Wal(
          timerStart: 1700000000,
          codec: BleAudioCodec.pcm16,
          seconds: 1,
          storage: WalStorage.disk,
          status: WalStatus.miss,
          filePath: 'synthetic.bin',
          onDeviceOnly: true,
          onDevicePreparedUpload: prepared,
        );
        var saves = 0;
        final sync = LocalWalSyncImpl(
          _Listener(),
          persistWals: (_) async {
            saves++;
          },
        )..testWals = [wal];
        final controller = OnDeviceTranscriptionController(
          model: FakeOnDeviceModel(),
          power: FakePhonePowerSource(),
        )..debugActivate();
        addTearDown(controller.dispose);
        await controller.model.remove();
        var modelCalls = 0, sends = 0;
        final runner = OnDeviceRunner(
          sync: sync,
          controller: controller,
          publish: (_) {},
          transcribeChunk: (_, __) async {
            modelCalls++;
            throw StateError('must not recognize');
          },
          send: (_) async {
            sends++;
            return http.Response('', 503);
          },
        );
        addTearDown(runner.dispose);
        await runner.run(transcribeNow: true);
        expect(runner.lastError, 'continuation_disabled');
        expect(wal.status, WalStatus.uploadRejected);
        expect(wal.onDevicePreparedUpload, isNull);
        expect(wal.onDeviceUploadFailure, 'continuation_disabled');
        final restored = Wal.fromJson(
          jsonDecode(jsonEncode(wal.toJson())) as Map<String, dynamic>,
        );
        expect(restored.onDeviceUploadFailure, 'continuation_disabled');
        expect(restored.status, WalStatus.uploadRejected);
        final saved = saves;
        await runner.run(transcribeNow: true);
        expect(saves, saved);
        expect(modelCalls, 0);
        expect(sends, 0);
        expect(await file.exists(), isTrue);
      },
    );
  }
  test('local summaries survive refresh only with a bound digest and the feature on', () {
    final segments = [
      TranscriptSegment(
        id: '1',
        text: 'Synthetic speech.',
        speaker: 'SPEAKER_00',
        isUser: false,
        personId: null,
        start: 0,
        end: 1,
        translations: const [],
        sttProvider: 'on_device:synthetic',
      ),
    ];
    final projection = {
      'transcript_sha256': onDeviceTranscriptHash(segments),
      'schema_version': 1,
      'action_items': [],
      'provenance': {
        'runtime': 'local',
        'device_class': 'iphone',
        'model_id': 'apple-foundation-models',
        'generated_at': '2026-10-14T00:00:00Z',
      },
      'structure': {'title': 'Local title', 'overview': 'Local overview'},
    };
    final row = ServerConversation(
      id: 'test',
      createdAt: DateTime.utc(2026),
      structured: Structured('Cloud title', ''),
      transcriptSegments: segments,
      clientProcessing: projection,
    );
    expect(applyOnDeviceProjection(row, enabled: false), same(row));
    expect(
      applyOnDeviceProjection(row, enabled: true).structured.title,
      'Local title',
    );
    segments.first.text = 'Different speech.';
    expect(applyOnDeviceProjection(row, enabled: true), same(row));
  });

  test('v5 digest binds attribution and canonical UTF8 fields', () {
    TranscriptSegment segment(String text, {bool user = false}) => TranscriptSegment(
          id: '1',
          text: text,
          speaker: 'SPEAKER_00',
          isUser: user,
          personId: null,
          start: 0,
          end: 1,
          translations: const [],
        );
    expect(
      onDeviceTranscriptHash([segment(' hello ')]),
      onDeviceTranscriptHash([segment('hello')]),
    );
    expect(
      onDeviceTranscriptHash([segment('hello')]),
      isNot(onDeviceTranscriptHash([segment('hello', user: true)])),
    );
    expect(
      onDeviceTranscriptHash([]),
      'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
    );
  });

  test('scheduled processing respects the shared ledger hold after headless receipt replay', () async {
    SharedPreferencesUtil().uid = 'synthetic-owner';
    final bytes = await (await recording()).readAsBytes();
    final id = LiveWalReceipt.newId();
    final basename = LiveWalReceipt.uniqueName(
      'audio_phone_pcm16_16000_1_1700000000.bin',
      id,
    );
    final audio = File('${directory.path}/$basename');
    final captured = Wal(
      timerStart: 1700000000,
      codec: BleAudioCodec.pcm16,
      seconds: 61,
      totalFrames: 6100,
      status: WalStatus.miss,
      onDeviceOnly: true,
      ownerUid: 'synthetic-owner',
    );
    await LiveWalReceipt.prepare(audio, captured, id, bytes);
    await audio.writeAsBytes(bytes, flush: true);
    final sync = LocalWalSyncImpl(
      _Listener(),
      persistWals: (rows) async {
        expect(await WalFileManager.saveWals(rows), isTrue);
      },
    );
    await sync.loadForOnDeviceWorker();
    final held = sync.testWals.single;
    expect(held.holdForUser, isTrue);
    expect(held.ownerUid, 'synthetic-owner');
    expect(held.onDeviceOnly, isTrue);
    expect(held.filePath, basename);
    final controller = OnDeviceTranscriptionController(
      model: FakeOnDeviceModel(),
      power: FakePhonePowerSource(
        const PhonePowerState(isCharging: true, batteryPercent: 100),
      ),
    )..debugActivate();
    var cloudSends = 0;
    final runner = OnDeviceRunner(
      sync: sync,
      controller: controller,
      publish: (_) {},
      cloudBaseUrl: 'http://127.0.0.1:1/',
      transcribeChunk: (_, __) async => const OnDeviceBatchResult(
        engine: 'synthetic',
        text: 'Synthetic speech',
        words: [OnDeviceWord('Synthetic speech', 0, 1)],
      ),
      send: (request) async {
        if (request.method == 'POST') cloudSends++;
        return http.Response('', 503);
      },
    );
    addTearDown(runner.dispose);
    addTearDown(controller.dispose);
    await runner.run();
    expect(cloudSends, 0);
    expect(await audio.length(), bytes.length);
    final indexed = (await WalFileManager.loadIndexedWals()).single;
    expect(indexed.ownerUid, 'synthetic-owner');
    expect(indexed.filePath, basename);
    expect(indexed.holdForUser, isTrue);
    expect(indexed.onDeviceConversation, isNull);
  });
  group('Android model follows the transcription language', () {
    AsrModelSpec spec(AsrModelId id) => AsrModelSpec(
          id: id,
          engine: 'test_${id.name}',
          displayName: id.name,
          repo: 'repo-${id.name}',
          revision: '1111111111111111111111111111111111111111',
          files: const [AsrModelFile('tokens.txt', 8, '00')],
          languages: const {},
          needsLargeRam: false,
        );

    Future<({SherpaOnDeviceModel model, Directory root})> parakeetInstalled() async {
      final root = Directory('${directory.path}/models');
      final dir = Directory('${root.path}/parakeetV3')..createSync(recursive: true);
      File('${dir.path}/tokens.txt').writeAsBytesSync(List.filled(8, 65));
      File('${dir.path}/$installedMarker').writeAsStringSync('1111111111111111111111111111111111111111');
      final model = SherpaOnDeviceModel(
        readDevice: () async => const AsrDevice(arm64: true, ramMiB: 8000),
        readSettings: () => const OnDeviceSettings(),
        root: () async => root,
        choose: ({required language, required picked, required device}) => AsrChoice(
          spec(
            language == 'ja' ? AsrModelId.senseVoice : AsrModelId.parakeetV3,
          ),
          AsrChoiceReason.auto,
          language: language,
        ),
      );
      return (model: model, root: root);
    }

    Future<Wal> pendingWal() async {
      await recording(frames: 100);
      return Wal(
        timerStart: 1700000000,
        codec: BleAudioCodec.pcm16,
        seconds: 1,
        status: WalStatus.miss,
        storage: WalStorage.disk,
        filePath: 'synthetic.bin',
        onDeviceOnly: true,
      );
    }

    test('a switch to a language whose model is missing keeps the audio and offers the download', () async {
      SharedPreferencesUtil().userPrimaryLanguage = 'en';
      final (:model, :root) = await parakeetInstalled();
      await model.refresh();
      expect(model.status.isInstalled, isTrue);
      final wal = await pendingWal();
      var persists = 0;
      final sync = LocalWalSyncImpl(
        _Listener(),
        persistWals: (_) async => persists++,
      );
      sync.testWals = [wal];
      final controller = OnDeviceTranscriptionController(
        model: model,
        power: FakePhonePowerSource(),
      );
      controller.debugActivate(
        settings: const OnDeviceSettings(
          enabled: true,
          keepEverythingOnDevice: true,
        ),
      );
      final rows = <ServerConversation>[];
      final runner = OnDeviceRunner(
        sync: sync,
        controller: controller,
        publish: rows.add,
      );
      addTearDown(runner.dispose);
      addTearDown(controller.dispose);

      SharedPreferencesUtil().userPrimaryLanguage = 'ja';
      await runner.run(transcribeNow: true);
      expect(model.engine, 'test_senseVoice');
      expect(model.status.phase, OnDeviceModelPhase.notDownloaded);
      expect(runner.lastError, isNull);
      expect(persists, 0);
      expect(rows, isEmpty);
      expect(wal.onDeviceConversation, isNull);
      expect(File('${directory.path}/synthetic.bin').existsSync(), isTrue);
      expect(Directory('${root.path}/parakeetV3').existsSync(), isTrue);

      // Back to English: the installed model counts again on the next run's check.
      SharedPreferencesUtil().userPrimaryLanguage = 'en';
      await model.refresh();
      expect(model.status.isInstalled, isTrue);
    });

    test('a switch between the model check and the group skips the group without an error', () async {
      SharedPreferencesUtil().userPrimaryLanguage = 'en';
      final (:model, root: _) = await parakeetInstalled();
      await model.refresh();
      final wal = await pendingWal();
      final sync = LocalWalSyncImpl(_Listener(), persistWals: (_) async {});
      sync.testWals = [wal];
      // The controller reads power after the runner's model check, just before the groups run.
      final controller = OnDeviceTranscriptionController(
        model: model,
        power: _PowerHook(
          () => SharedPreferencesUtil().userPrimaryLanguage = 'ja',
        ),
      );
      controller.debugActivate(
        settings: const OnDeviceSettings(
          enabled: true,
          keepEverythingOnDevice: true,
        ),
      );
      final rows = <ServerConversation>[];
      final runner = OnDeviceRunner(
        sync: sync,
        controller: controller,
        publish: rows.add,
      );
      addTearDown(runner.dispose);
      addTearDown(controller.dispose);

      await runner.run(transcribeNow: true);
      expect(runner.lastError, isNull);
      expect(controller.isTranscribing, isFalse);
      expect(model.status.phase, OnDeviceModelPhase.notDownloaded);
      expect(rows, isEmpty);
      expect(wal.onDeviceConversation, isNull);
      expect(sync.testWals.single.status, WalStatus.miss);
    });
  });
}
