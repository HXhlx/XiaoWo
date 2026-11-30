import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';

void main() {
  Uint8List seconds(int s) => Uint8List(16000 * 2 * s);

  test('accepts a long-enough sample and advances the prompt', () async {
    void Function(Uint8List)? feed;
    final c = OwnerVoiceprintController(
      startMic: (onPcm) async => feed = onPcm,
      stopMic: () {},
    );
    await c.startRecording();
    feed!(seconds(6));
    await c.stopRecording();
    expect(c.error, isNull);
    expect(c.promptIndex, 1);
    expect(c.samples, hasLength(1));
  });

  test('rejects samples shorter than five seconds', () async {
    void Function(Uint8List)? feed;
    final c = OwnerVoiceprintController(
      startMic: (onPcm) async => feed = onPcm,
      stopMic: () {},
    );
    await c.startRecording();
    feed!(seconds(2));
    await c.stopRecording();
    expect(c.promptIndex, 0);
    expect(c.samples, isEmpty);
    expect(c.error, isNotNull);
  });

  test('finish requires all three samples', () async {
    final c = OwnerVoiceprintController(
      startMic: (_) async {},
      stopMic: () {},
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
}