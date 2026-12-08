import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/local_backend/sensevoice_stt_surface.dart';
import 'package:omi/services/sockets/on_device_live_provider.dart';
import 'package:omi/services/freemium_transcription_service.dart';
import 'package:omi/models/stt_provider.dart';
import 'package:omi/utils/audio/wav_bytes.dart';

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
  }) =>
      LiveAsrState(
        pickedWhisperSize: picked,
        senseVoiceDownloaded: senseVoice,
        whisperModelPath: whisper,
        lowMemory: lowMemory,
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
