import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_backend/embedded.dart';
import 'package:omi/local_backend/system_asr_surface.dart';
import 'package:omi/utils/audio/wav_bytes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.omi/system_asr');
  late List<MethodCall> calls;
  // null reply => the mock answers null; [throwChannelError] => PlatformException.
  Map<String, Object?>? nextResponse;
  var throwChannelError = false;

  setUp(() {
    calls = [];
    nextResponse = {'ok': true, 'text': '今天天气不错。'};
    throwChannelError = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        calls.add(call);
        if (throwChannelError) throw PlatformException(code: 'channel_error');
        return nextResponse;
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  final pcm = Uint8List(16000 * 2 * 2); // 2 s of mono PCM16 silence
  Uint8List wav() => WavBytes.fromPcm(pcm, sampleRate: 16000, numChannels: 1).asBytes();

  // A client-authored multipart form carrying the `file` part.
  Uint8List multipart(Uint8List audio) {
    final parts = BytesBuilder();
    parts.add(utf8.encode(
      '--BOUND\r\n'
      'Content-Disposition: form-data; name="file"; filename="audio.wav"\r\n'
      'Content-Type: audio/wav\r\n'
      '\r\n',
    ));
    parts.add(audio);
    parts.add(utf8.encode('\r\n--BOUND--\r\n'));
    return parts.toBytes();
  }

  test('a PCM buffer is wrapped into WAV and recognized as one segment', () async {
    final res = await SystemAsrSurface().transcribePcm(pcm, sampleRate: 16000, channels: 1, language: 'zh');

    expect(res.text, '今天天气不错。');
    expect(res.segments.single.start, 0);
    expect(res.segments.single.end, closeTo(2, 1e-9));
    final call = calls.single;
    expect(call.method, 'recognize');
    expect((call.arguments as Map)['language'], 'zh');
    final sent = (call.arguments as Map)['wav'] as Uint8List;
    // RIFF....WAVE header kept: the native side strips it itself.
    expect(sent.sublist(0, 4), [0x52, 0x49, 0x46, 0x46]);
    expect(sent.sublist(8, 12), [0x57, 0x41, 0x56, 0x45]);
    expect(sent.length, 44 + pcm.length);
  });

  test('a stereo WAV is timed from the fmt chunk channels, not as mono', () async {
    final stereo = Uint8List(16000 * 2 * 2); // 1 s of stereo PCM16
    final res = await SystemAsrSurface().transcribePcm(stereo, sampleRate: 16000, channels: 2);

    expect(res.segments.single.end, closeTo(1, 1e-9));
    final sent = (calls.single.arguments as Map)['wav'] as Uint8List;
    expect(ByteData.sublistView(sent).getUint16(22, Endian.little), 2);
  });

  test('a silent recognizer answer yields empty text and no segment', () async {
    nextResponse = {'ok': true, 'text': ' '};

    final res = await SystemAsrSurface().transcribePcm(pcm);

    expect(res.text, '');
    expect(res.segments, isEmpty);
    // No language hint: the argument is omitted, not sent as null.
    expect((calls.single.arguments as Map).containsKey('language'), isFalse);
  });

  test('a multipart body reaches the recognizer as the bare file part', () async {
    await SystemAsrSurface().transcribeMultipart(
      multipart(wav()),
      'multipart/form-data; boundary=BOUND',
    );

    expect(calls.single.method, 'recognize');
    expect((calls.single.arguments as Map)['wav'], wav());
  });

  test('a non-multipart body is forwarded unchanged', () async {
    await SystemAsrSurface().transcribeMultipart(wav(), 'audio/wav');

    expect((calls.single.arguments as Map)['wav'], wav());
  });

  test('an unavailable recognizer throws SttException so the chain moves on', () async {
    nextResponse = {'ok': false, 'reason': 'unavailable'};

    await expectLater(
      SystemAsrSurface().transcribePcm(pcm),
      throwsA(isA<SttException>().having((e) => e.message, 'message', contains('unavailable'))),
    );
  });

  test('a channel failure is mapped to SttException', () async {
    throwChannelError = true;

    await expectLater(
      SystemAsrSurface().transcribePcm(pcm),
      throwsA(isA<SttException>().having((e) => e.message, 'message', contains('channel failed'))),
    );
  });

  test('an unregistered channel (no native handler) throws SttException', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);

    await expectLater(
      SystemAsrSurface().transcribePcm(pcm),
      throwsA(isA<SttException>().having((e) => e.message, 'message', contains('unavailable'))),
    );
  });

  test('a null reply throws instead of being read as text', () async {
    nextResponse = null;

    await expectLater(
      SystemAsrSurface().transcribePcm(pcm),
      throwsA(isA<SttException>().having((e) => e.message, 'message', contains('no reply'))),
    );
  });

  test('available() reflects the native recognizer flag', () async {
    // The native side answers the `available` probe true on Android 13+ with a
    // recognition service; any other answer reads false.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'available' ? true : null;
    });
    expect(await SystemAsrSurface().available(), isTrue);
    expect(calls.single.method, 'available');

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => call.method == 'available' ? false : null);
    expect(await SystemAsrSurface().available(), isFalse);
  });

  test('available() is false when the channel is unregistered or fails', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    expect(await SystemAsrSurface().available(), isFalse);

    throwChannelError = true;
    expect(await SystemAsrSurface().available(), isFalse);
  });
}
