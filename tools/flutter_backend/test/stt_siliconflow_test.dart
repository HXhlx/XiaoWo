import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/provider_router.dart';
import 'package:flutter_backend/src/provider_settings.dart';
import 'package:test/test.dart';

/// R-07: the siliconflow card's ASR must hit the provider's OpenAI-style
/// `POST <base>/audio/transcriptions` (multipart `file` + `model`, Bearer
/// auth, `{"text": ...}` reply), not the local worker's `/v1/transcribe`.
void main() {
  late LocalDb db;
  late HttpServer server;
  late ProviderRouter router;
  final seen = <_Seen>[];

  ProviderSettings settingsFor(String asr) => ProviderSettings.decode(
        jsonEncode({
          'version': 1,
          'accounts': [
            {
              'id': 'siliconflow',
              'baseUrl': 'http://127.0.0.1:${server.port}/v1',
            },
          ],
          'routing': {
            'asr': {'primary': asr, 'fallbacks': <String>[]},
            'tts': {'primary': 'local-tts', 'fallbacks': <String>[]},
            'realtime': {'primary': '', 'fallbacks': <String>[]},
            'llm': {'primary': '', 'fallbacks': <String>[]},
          },
        }),
      );

  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
    seen.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = await req.fold<List<int>>(<int>[], (a, b) => a..addAll(b));
      seen.add(_Seen(
        method: req.method,
        path: req.uri.path,
        authorization: req.headers.value('authorization'),
        body: String.fromCharCodes(body),
      ));
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'text': '硅基流动转写结果'}));
      await req.response.close();
    });
    router = ProviderRouter(db, probeKeys: false);
  });

  tearDown(() async {
    db.close();
    await server.close(force: true);
  });

  test('siliconflow ASR goes to /v1/audio/transcriptions with file+model and Bearer', () async {
    router.save(settingsFor('siliconflow'));
    router.keys.setKey('siliconflow', 'sk-fake-key');

    final pcm = Uint8List.fromList(List<int>.generate(3200, (i) => (i % 32) - 16));
    final result = await router.sttSurface().transcribePcm(pcm, sampleRate: 16000, channels: 1, language: 'zh');

    expect(result.text, '硅基流动转写结果');
    expect(seen.length, 1);
    final req = seen.single;
    expect(req.method, 'POST');
    expect(req.path, '/v1/audio/transcriptions');
    expect(req.authorization, 'Bearer sk-fake-key');
    expect(req.body, contains('name="file"'));
    expect(req.body, contains('name="model"'));
    // The card-resolved ASR model rides along in the multipart `model` field.
    expect(req.body, contains('XingChenAGI/XingChenASR-V3.2-Ultra'));
  });

  test('local-stt keeps the local /v1/transcribe path', () async {
    // Point local-stt's HTTP worker at the fake server (embedded builds inject
    // an in-process surface; the standalone harness keeps the worker port).
    final settings = ProviderSettings.decode(
      jsonEncode({
        'version': 1,
        'accounts': [
          {'id': 'local-stt', 'baseUrl': 'http://127.0.0.1:${server.port}'},
        ],
        'routing': {
          'asr': {'primary': 'local-stt', 'fallbacks': <String>[]},
          'tts': {'primary': 'local-tts', 'fallbacks': <String>[]},
          'realtime': {'primary': '', 'fallbacks': <String>[]},
          'llm': {'primary': '', 'fallbacks': <String>[]},
        },
      }),
    );
    router.save(settings);

    final pcm = Uint8List.fromList(List<int>.generate(640, (i) => i & 0xff));
    final result = await router.sttSurface().transcribePcm(pcm, sampleRate: 16000, channels: 1);
    // The fake replies {"text": ...} for any path; the assertion is the path.
    expect(result.text, '硅基流动转写结果');
    expect(seen.single.path, '/v1/transcribe');
  });
}

class _Seen {
  _Seen({required this.method, required this.path, required this.authorization, required this.body});
  final String method;
  final String path;
  final String? authorization;
  final String body;
}