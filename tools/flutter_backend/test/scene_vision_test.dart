import 'dart:convert';
import 'dart:io';

import 'package:flutter_backend/embedded.dart';
import 'package:flutter_backend/src/conversation.dart';
import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/model_profile.dart';
import 'package:flutter_backend/src/provider_router.dart';
import 'package:flutter_backend/src/scene_vision.dart';
import 'package:flutter_backend/src/store.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:web_socket_channel/io.dart';

void main() {
  test('image chunks reassemble in order and ignore a bad frame', () {
    final assembler = ImageChunkAssembler();
    expect(
      assembler.add({'id': 'p', 'index': 1, 'total': 2, 'data': 'BB'}),
      isNull,
    );
    expect(assembler.add({'id': 'p', 'index': 9, 'total': 2, 'data': 'nope'}), isNull);
    expect(
      assembler.add({'id': 'p', 'index': 0, 'total': 2, 'data': 'AA'}),
      'AABB',
    );
  });

  test('scene model follows the multimodal profile, not the name', () {
    expect(isMultimodalModel('Qwen/Qwen3-VL-8B-Instruct'), isTrue);
    expect(isMultimodalModel('cactus-qwen3.5-0.8b-int4'), isTrue);
    expect(isMultimodalModel('deepseek-ai/DeepSeek-OCR'), isFalse);
    expect(isMultimodalModel('qwen3-0.6b-q4_k_m'), isFalse);
    expect(
      sceneModelFor(ResolvedChannel(
        id: 'siliconflow',
        base: 'http://example',
        model: 'deepseek-ai/DeepSeek-OCR',
        voice: '',
      )),
      'Qwen/Qwen3-VL-32B-Instruct',
    );
    expect(
      sceneModelFor(ResolvedChannel(
        id: 'local-llm',
        base: '',
        model: 'qwen3-0.6b-q4_k_m',
        voice: '',
      )),
      'edge-llama-qwen3.5-0.8b-q4_k_m',
    );
  });

  test('listen socket describes a reassembled photo', () async {
    final vision = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => vision.close(force: true));
    vision.listen((req) async {
      final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
      final content = body['messages'][0]['content'] as List;
      expect(content[1]['image_url']['url'], startsWith('data:image/jpeg;base64,AAAA'));
      expect(body['model'], 'Qwen/Qwen3-VL-8B-Instruct');
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({
          'choices': [
            {'message': {'content': '面前是一张空桌。'}},
          ],
        }));
      await req.response.close();
    });

    final dir = Directory.systemTemp.createTempSync('xiaowo_scene_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final server = await LocalBackendServer.start(dbPath: '${dir.path}/test.db');
    addTearDown(server.close);

    final settings = {
      'version': 1,
      'accounts': [
        {
          'id': 'custom',
          'baseUrl': 'http://127.0.0.1:${vision.port}/v1',
          'capabilities': ['vision', 'llm'],
          'selectedModels': {'vision': 'Qwen/Qwen3-VL-8B-Instruct'},
        },
      ],
      'routing': {
        'asr': {'primary': '', 'fallbacks': <String>[]},
        'tts': {'primary': '', 'fallbacks': <String>[]},
        'realtime': {'primary': '', 'fallbacks': <String>[]},
        'llm': {'primary': '', 'fallbacks': <String>[]},
        'vision': {'primary': 'custom', 'fallbacks': <String>[]},
      },
    };
    final put = await http.put(
      Uri.parse('${server.uri}/v1/provider/settings'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode(settings),
    );
    expect(put.statusCode, 200, reason: put.body);
    final key = await http.put(
      Uri.parse('${server.uri}/v1/provider/key'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'id': 'custom', 'key': 'sk-test'}),
    );
    expect(key.statusCode, 200, reason: key.body);

    final channel = IOWebSocketChannel.connect(
      Uri.parse('${server.uri}/v4/listen?client_conversation_id=c-photo').replace(scheme: 'ws'),
    );
    await channel.ready;
    final events = <Map<String, dynamic>>[];
    final done = channel.stream.listen((frame) {
      final decoded = jsonDecode(frame as String);
      if (decoded is Map<String, dynamic> && decoded.containsKey('type')) {
        events.add(decoded);
      }
    });
    channel.sink.add(jsonEncode({
      'type': 'image_chunk',
      'id': 'temp_img_1',
      'index': 0,
      'total': 2,
      'data': 'AAAA',
    }));
    channel.sink.add(jsonEncode({
      'type': 'image_chunk',
      'id': 'temp_img_1',
      'index': 1,
      'total': 2,
      'data': 'BBBB',
    }));

    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (events.where((e) => e['type'] == 'photo_described').isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await done.cancel();
    await channel.sink.close();

    final processing = events.where((e) => e['type'] == 'photo_processing').single;
    final described = events.where((e) => e['type'] == 'photo_described').single;
    expect(processing['temp_id'], 'temp_img_1');
    expect(described['photo_id'], processing['photo_id']);
    expect(described['description'], '面前是一张空桌。');
    expect(described['discarded'], isFalse);
  });

  test('a stored photo is returned with the conversation', () async {
    final db = LocalDb.inMemory();
    addTearDown(db.close);
    await db.migrate();
    final store = ConversationStore(db);
    store.upsert(Conversation(id: 'c1', startedAt: DateTime.utc(2026, 12, 2)));
    store.appendPhoto('c1', {
      'id': 'p1',
      'base64': 'AAAA',
      'description': '一张桌子。',
      'discarded': false,
    });
    final got = store.get('c1');
    expect(got?.photos.single['description'], '一张桌子。');
    store.delete('c1');
    expect(store.photosOf('c1'), isEmpty);
  });
}
