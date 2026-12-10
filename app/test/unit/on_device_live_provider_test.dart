import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/local_backend/sensevoice_stt_surface.dart';
import 'package:omi/services/sockets/on_device_live_provider.dart';
import 'package:omi/services/freemium_transcription_service.dart';
import 'package:omi/models/stt_provider.dart';
import 'package:omi/utils/audio/wav_bytes.dart';
import 'package:omi/utils/logger.dart';

/// A fake SenseVoice decoder that records window PCM and returns a fixed text
/// (the same seam `sensevoice_stt_surface_test.dart` uses).
class _FakeSenseVoice implements SenseVoiceDecoder {
  final calls = <({Uint8List pcm, int sampleRate, String modelRoot, bool punctuate})>[];
  String text = '今天天气不错，适合散步。';

  @override
  Future<String> transcribe({
    required Uint8List pcm16,
    required int sampleRate,
    required String modelRoot,
    required bool punctuate,
  }) async {
    calls.add((pcm: pcm16, sampleRate: sampleRate, modelRoot: modelRoot, punctuate: punctuate));
    return text;
  }

  @override
  void dispose() {}
}

/// A fake `com.omi/system_asr` channel: records methods and answers `recognize`
/// with [text] (null → an ok:false reply, i.e. the recognizer could not finish).
class _RecordingChannel extends MethodChannel {
  _RecordingChannel(this.text) : super('com.omi/system_asr');

  final String? text;
  final methods = <String>[];

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    methods.add(method);
    if (method == 'recognize') {
      return (text == null ? {'ok': false, 'reason': 'error_7'} : {'ok': true, 'text': text}) as T;
    }
    return super.invokeMethod<T>(method, arguments);
  }
}

void main() {
  late Directory root;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    root = await Directory.systemTemp.createTemp('omi-live-provider');
    modelsRootOverrideForTesting = root.path;
  });

  tearDown(() async {
    modelsRootOverrideForTesting = null;
    SenseVoiceDecoder.overrideForTesting(null);
    await root.delete(recursive: true);
  });

  Future<void> writeSenseVoiceFiles() async {
    for (final f in kOnDeviceModels['local-sensevoice']!) {
      final file = File('${root.path}/${f.relativePath}');
      await file.parent.create(recursive: true);
      await file.writeAsBytes([1, 2, 3]);
    }
  }

  LiveAsrState state({
    String picked = '',
    bool senseVoice = false,
    String? whisper,
    bool lowMemory = false,
    bool system = false,
  }) =>
      LiveAsrState(
        pickedWhisperSize: picked,
        senseVoiceDownloaded: senseVoice,
        whisperModelPath: whisper,
        lowMemory: lowMemory,
        systemAvailable: system,
      );

  group('chooseLiveEngine', () {
    test('no explicit choice defaults to SenseVoice, downloaded or not', () {
      expect(
          chooseLiveEngine(state(senseVoice: true)), // default words: senseVoice:true, rest default
          LiveAsrEngine.senseVoice);
      expect(chooseLiveEngine(state()), LiveAsrEngine.senseVoice);
    });

    test('an explicitly picked whisper size keeps whisper', () {
      for (final size in ['base', 'small', 'medium', 'large-v1', 'large-v2']) {
        expect(chooseLiveEngine(state(picked: size, senseVoice: true, whisper: '/m/ggml-$size.bin')),
            LiveAsrEngine.whisper,
            reason: size);
      }
      // tiny is the un-picked default: still SenseVoice.
      expect(chooseLiveEngine(state(picked: 'tiny', senseVoice: true, whisper: '/m/ggml-tiny.bin')),
          LiveAsrEngine.senseVoice);
    });

    test('SenseVoice not downloaded but whisper is: whisper', () {
      expect(chooseLiveEngine(state(whisper: '/m/ggml-base.bin')), LiveAsrEngine.whisper);
    });

    test('low memory falls back to whisper over SenseVoice', () {
      expect(chooseLiveEngine(state(senseVoice: true, whisper: '/m/ggml-tiny.bin', lowMemory: true)),
          LiveAsrEngine.whisper);
      // Low memory with no whisper model still lands whisper (setup), not SenseVoice.
      expect(chooseLiveEngine(state(senseVoice: true, lowMemory: true)), LiveAsrEngine.whisper);
    });

    test('preferSystem picks the system recognizer for a whole clip', () {
      // A whole clip with the phone recognizer available uses it before any
      // model, regardless of what is downloaded.
      expect(chooseLiveEngine(state(senseVoice: true, system: true), preferSystem: true), LiveAsrEngine.system);
      expect(chooseLiveEngine(state(system: true), preferSystem: true), LiveAsrEngine.system);
    });

    test('without preferSystem the system recognizer is never chosen (live window)', () {
      // The ~5 s live window passes preferSystem false: the system recognizer is
      // skipped even when available, because it restarts too slowly per window.
      expect(chooseLiveEngine(state(senseVoice: true, system: true)), LiveAsrEngine.senseVoice);
      expect(chooseLiveEngine(state(whisper: '/m/ggml-base.bin', system: true)), LiveAsrEngine.whisper);
    });

    test('preferSystem but no system recognizer falls to the local model', () {
      // No recognizer / no permission / below Android 13: systemAvailable false,
      // the chain moves to the local models exactly as without preferSystem.
      expect(chooseLiveEngine(state(senseVoice: true), preferSystem: true), LiveAsrEngine.senseVoice);
      expect(chooseLiveEngine(state(whisper: '/m/ggml-base.bin'), preferSystem: true), LiveAsrEngine.whisper);
    });

    test('an explicitly picked whisper size still wins over the system recognizer', () {
      // The reader's own pick is honoured before the system-first default.
      expect(chooseLiveEngine(state(picked: 'base', whisper: '/m/ggml-base.bin', system: true), preferSystem: true),
          LiveAsrEngine.whisper);
    });
  });

  group('OnDeviceLiveProvider window wiring', () {
    test('a SenseVoice window emits its text as one segment and advances the clock', () async {
      await writeSenseVoiceFiles();
      final decoder = _FakeSenseVoice();
      SenseVoiceDecoder.overrideForTesting(decoder);
      final provider = OnDeviceLiveProvider(resolveState: () async => state(senseVoice: true));

      final wav = WavBytes.fromPcm(Uint8List(16000 * 2 * 5), sampleRate: 16000, numChannels: 1).asBytes();
      final result = await provider.transcribe(wav, audioOffsetSeconds: 3);

      expect(decoder.calls.single.pcm, isNotEmpty);
      expect(decoder.calls.single.sampleRate, 16000);
      expect(decoder.calls.single.modelRoot, root.path);
      expect(result!.segments.single.text, decoder.text);
      expect(result.segments.single.start, 3);
      expect(result.segments.single.end, closeTo(8, 0.001));
      expect(result.audioEndSeconds, closeTo(8, 0.001));
      provider.dispose();
    });

    test('only a punctuation result is dropped but the clock still advances', () async {
      await writeSenseVoiceFiles();
      final decoder = _FakeSenseVoice()..text = '。';
      SenseVoiceDecoder.overrideForTesting(decoder);
      final provider = OnDeviceLiveProvider(resolveState: () async => state(senseVoice: true));

      final result = await provider.transcribe(
          WavBytes.fromPcm(Uint8List(16000 * 2 * 5), sampleRate: 16000, numChannels: 1).asBytes(),
          audioOffsetSeconds: 0);

      expect(decoder.calls, hasLength(1));
      expect(result, isNotNull);
      expect(result!.isEmpty, isTrue);
      expect(result.segments, isEmpty);
      expect(result.audioEndSeconds, closeTo(5, 0.001));
      provider.dispose();
    });

    test('whitespace-only is dropped too', () async {
      await writeSenseVoiceFiles();
      final decoder = _FakeSenseVoice()..text = ' \n  ';
      SenseVoiceDecoder.overrideForTesting(decoder);
      final provider = OnDeviceLiveProvider(resolveState: () async => state(senseVoice: true));

      final result = await provider.transcribe(
          WavBytes.fromPcm(Uint8List(16000 * 2), sampleRate: 16000, numChannels: 1).asBytes(),
          audioOffsetSeconds: 1);

      expect(result!.isEmpty, isTrue);
      expect(result.audioEndSeconds, closeTo(2, 0.001));
      provider.dispose();
    });

    test('a whole clip with the system recognizer uses it and emits its text', () async {
      // preferSystem (phone-mic 此手机 path) with the recognizer available: no
      // model is touched, the system text becomes one segment.
      final channel = _RecordingChannel('系统识别结果');
      final provider = OnDeviceLiveProvider(
        resolveState: () async => state(senseVoice: true, system: true),
        preferSystem: true,
        systemChannel: channel,
      );

      final result = await provider
          .transcribe(WavBytes.fromPcm(Uint8List(16000 * 2 * 3), sampleRate: 16000, numChannels: 1).asBytes());

      expect(channel.methods, ['recognize']);
      expect(result!.segments.single.text, '系统识别结果');
      expect(result.segments.single.sttProvider, 'on_device:system');
      provider.dispose();
    });

    test('a failed system result falls back to SenseVoice and logs the reason', () async {
      // The system recognizer reports ok:false (a clip it could not finish, or
      // the MIUI crash shape of D-B6c-1): the same clip must be re-run on the
      // local model instead of aborting the group, and the reason must be logged.
      await writeSenseVoiceFiles();
      final decoder = _FakeSenseVoice();
      SenseVoiceDecoder.overrideForTesting(decoder);
      final provider = OnDeviceLiveProvider(
        resolveState: () async => state(senseVoice: true, system: true),
        preferSystem: true,
        systemChannel: _RecordingChannel(null),
      );

      final result = await provider
          .transcribe(WavBytes.fromPcm(Uint8List(16000 * 2), sampleRate: 16000, numChannels: 1).asBytes());

      expect(decoder.calls, hasLength(1), reason: 'the clip is re-run on SenseVoice');
      expect(result!.segments.single.text, decoder.text);
      expect(result.segments.single.sttProvider, 'on_device:sense_voice');
      final reasons = Logger.instance.talker.history.map((e) => '${e.message}').toList();
      expect(reasons.any((m) => m.contains('system recognizer failed')), isTrue,
          reason: 'a fallback names why the system recognizer was skipped');
      provider.dispose();
    });
  });

  group('shared SenseVoice model', () {
    test('an already-downloaded SenseVoice model is ready for both the live provider and the embedded backend',
        () async {
      // Same files the embedded backend's local-sensevoice card downloads.
      await writeSenseVoiceFiles();
      expect(await isOnDeviceModelDownloaded('local-sensevoice'), isTrue);

      final service = FreemiumTranscriptionService.testing(iosOverride: false);
      // checkReadiness reads the shared model, no whisper needed.
      expect(await service.checkReadiness(), FreemiumReadiness.ready);
      final config = service.createOnDeviceSttConfig();
      // No whisper size is pinned: live transcription defaults to SenseVoice.
      expect(config.model, isNull);
      expect(config.provider, SttProvider.onDeviceWhisper);
      expect(chooseLiveEngine(state(senseVoice: true)), LiveAsrEngine.senseVoice);

      // The embedded backend's surface resolves the same file under the same root
      // (one copy on disk), so it does not trigger a second download.
      final decoder = _FakeSenseVoice();
      SenseVoiceDecoder.overrideForTesting(decoder);
      final provider = OnDeviceLiveProvider(resolveState: () async => state(senseVoice: true));
      await provider.transcribe(WavBytes.fromPcm(Uint8List(16000 * 2), sampleRate: 16000, numChannels: 1).asBytes());
      expect(decoder.calls.single.modelRoot, root.path);
      provider.dispose();
    });
  });
}
