import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_backend/embedded.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/local_backend/sensevoice_stt_surface.dart';

/// Records what the surface hands the worker and answers with fixed text.
class _RecordingDecoder implements SenseVoiceDecoder {
  final calls = <({Uint8List pcm, int sampleRate, String modelRoot, bool punctuate})>[];
  String text = '今天天气不错。';
  var disposed = 0;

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
  void dispose() => disposed++;
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('omi-sv-surface');
    modelsRootOverrideForTesting = root.path;
  });

  tearDown(() async {
    modelsRootOverrideForTesting = null;
    SenseVoiceDecoder.overrideForTesting(null);
    SenseVoiceDecoder.instance.dispose();
    await root.delete(recursive: true);
  });

  Future<void> writeModel(String channelId) async {
    for (final f in kOnDeviceModels[channelId]!) {
      final file = File('${root.path}/${f.relativePath}');
      await file.parent.create(recursive: true);
      await file.writeAsBytes([1, 2, 3]);
    }
  }

  final pcm = Uint8List(16000 * 2 * 2); // 2 s of mono PCM16

  test('multipart WAV reaches the worker headerless with the model root, as one segment', () async {
    await writeModel('local-sensevoice');
    final decoder = _RecordingDecoder();
    SenseVoiceDecoder.overrideForTesting(decoder);

    final res = await SenseVoiceSttSurface().transcribeMultipart(wrapPcmAsWav(pcm).asBytes(), 'audio/wav');

    final call = decoder.calls.single;
    expect(call.pcm, pcm);
    expect(call.sampleRate, 16000);
    expect(call.modelRoot, root.path);
    expect(call.punctuate, isFalse, reason: 'no punct model on disk');
    expect(res.text, decoder.text);
    expect(res.segments.single.start, 0);
    expect(res.segments.single.end, closeTo(2, 1e-9));
  });

  test('punctuation model on disk turns the punctuator on; empty text yields no segment', () async {
    await writeModel('local-sensevoice');
    await writeModel('local-punct');
    final decoder = _RecordingDecoder()..text = '';
    SenseVoiceDecoder.overrideForTesting(decoder);

    final res = await SenseVoiceSttSurface().transcribePcm(pcm, sampleRate: 16000);

    expect(decoder.calls.single.punctuate, isTrue);
    expect(decoder.calls.single.pcm, pcm);
    expect(res.text, '');
    expect(res.segments, isEmpty);
  });

  test('missing model fails naming the card, before the worker is involved', () async {
    final decoder = _RecordingDecoder();
    SenseVoiceDecoder.overrideForTesting(decoder);

    await expectLater(
      SenseVoiceSttSurface().transcribePcm(pcm),
      throwsA(isA<SttException>().having((e) => e.message, 'message', contains('sensevoice'))),
    );
    expect(decoder.calls, isEmpty);
  });

  group('SenseVoiceDecoder worker', () {
    Future<String> request() => SenseVoiceDecoder.instance.transcribe(
          pcm16: Uint8List(3200),
          sampleRate: 16000,
          modelRoot: root.path,
          punctuate: false,
        );

    test('a decode failure is reported as SttException', () async {
      // The host has no sherpa runtime nor a real model: the worker answers
      // with a failure instead of dying, and the reply reaches the caller.
      await expectLater(
        request(),
        throwsA(isA<SttException>().having((e) => e.message, 'message', contains('decode failed'))),
      );
    });

    test('dispose fails what is in flight; the next request spawns a fresh worker', () async {
      await expectLater(request(), throwsA(isA<SttException>()));
      final inFlight = request();
      final failed = expectLater(
        inFlight,
        throwsA(isA<SttException>().having((e) => e.message, 'message', contains('disposed'))),
      );
      // Let the request register with the running worker before disposing.
      await Future<void>.delayed(Duration.zero);
      SenseVoiceDecoder.instance.dispose();
      await failed;
      // Respawned worker answers again (decode failure, not a teardown error).
      await expectLater(
        request(),
        throwsA(isA<SttException>().having((e) => e.message, 'message', contains('decode failed'))),
      );
    });

    test('a request racing teardown fails instead of waiting forever', () async {
      await expectLater(request(), throwsA(isA<SttException>()));
      final racing = request();
      final failed = expectLater(
        racing,
        throwsA(isA<SttException>().having((e) => e.message, 'message', contains('gone'))),
      );
      SenseVoiceDecoder.instance.dispose();
      await failed;
    });
  });
}
