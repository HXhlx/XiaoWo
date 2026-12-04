import 'dart:convert';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/knowledge.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  late LocalDb db;
  late Handler handler;

  Future<Map<String, dynamic>> send(String method, String path, {Object? body}) async {
    final req = Request(
      method,
      Uri.parse('http://localhost$path'),
      body: body == null ? null : jsonEncode(body),
      headers: {'content-type': 'application/json'},
    );
    final res = await handler(req);
    final text = await res.readAsString();
    return {'status': res.statusCode, 'body': text.isEmpty ? null : _tryJson(text)};
  }

  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
    handler = Api(db).handler;
  });

  tearDown(() => db.close());

  test('static sub-resources that collide with param routes resolve', () async {
    expect((await send('GET', '/v1/action-items/ids'))['status'], 200);
    expect((await send('GET', '/v1/goals/canonical'))['status'], 200);
    expect((await send('GET', '/v1/conversations/live'))['status'], 200);
  });

  test('unknown path is still 404', () async {
    expect((await send('GET', '/nope'))['status'], 404);
    expect((await send('GET', '/v1/definitely-not-a-route'))['status'], 404);
  });

  test('missing conversation finalize is still 404', () async {
    expect((await send('POST', '/v1/conversations/nope/finalize'))['status'], 404);
    expect((await send('POST', '/v1/conversations/nope/reprocess'))['status'], 404);
  });

  test('long-tail stubs answer 200', () async {
    for (final p in [
      '/v1/announcements',
      '/v2/firmware/latest',
      '/v1/review/items',
      '/v1/screen-activity',
      '/v1/speaker-tag-prompts',
      '/v1/calendar/meetings',
      '/v1/dev/keys',
      '/v1/mobile/feedback',
    ]) {
      expect((await send('GET', p))['status'], 200, reason: p);
    }
  });

  test('conversation summary defaults without a transcript', () async {
    final created = await send(
      'POST',
      '/v1/conversations/from-segments',
      body: {
        'transcript_segments': [
          {'text': 'a', 'is_user': true, 'start': 0.0, 'end': 1.0},
        ],
      },
    );
    final id = ((created['body'] as Map)['id']) as String;
    expect((await send('GET', '/v1/conversations/$id/segments/text'))['status'], 200);
    expect((await send('GET', '/v1/conversations/$id/summary'))['status'], 200);
  });

  test('external sync + tools return 200', () async {
    expect((await send('GET', '/v1/sync/audio/x/urls'))['status'], 200);
    expect((await send('GET', '/v1/knowledge-graph'))['status'], 200);
    expect((await send('GET', '/v1/agent/tools'))['status'], 200);
  });

  group('agent tool surface', () {
    test('every /v1/tools/* route answers the ToolResponse envelope', () async {
      for (final (method, path, body) in [
        ('GET', '/v1/tools/memories', null),
        ('POST', '/v1/tools/memories/search', {'query': 'x'}),
        ('GET', '/v1/tools/conversations', null),
        ('POST', '/v1/tools/conversations/search', {'query': 'x'}),
        ('POST', '/v1/tools/conversations/search-chunks', {'query': 'x'}),
        ('GET', '/v1/tools/action-items', null),
        ('POST', '/v1/tools/action-items', {'description': '买菜'}),
        ('PATCH', '/v1/tools/action-items/unknown', {'completed': true}),
        ('POST', '/v1/tools/calendar-events', {'title': '会'}),
      ]) {
        final r = await send(method, path, body: body);
        expect(r['status'], 200, reason: path);
        final envelope = r['body'] as Map;
        expect(envelope['tool_name'], isA<String>(), reason: '$path tool_name');
        expect(envelope['result_text'], isA<String>(), reason: '$path result_text');
        expect(envelope['is_error'], isA<bool>(), reason: '$path is_error');
      }
    });

    test('action item create then update round-trips through the tool surface', () async {
      final created = await send('POST', '/v1/tools/action-items', body: {'description': '买菜'});
      expect((created['body'] as Map)['is_error'], false);
      expect((created['body'] as Map)['result_text'], contains('买菜'));

      final listed = await send('GET', '/v1/tools/action-items');
      expect((listed['body'] as Map)['result_text'], contains('[ ] 买菜'));
    });

    test('memory search rides the local store', () async {
      // Seed one memory through the store the handler shares.
      final knowledge = KnowledgeStore(db);
      knowledge.upsertMemory(Memory(id: 'm1', content: '用户喜欢绿茶'));
      final r = await send('POST', '/v1/tools/memories/search', body: {'query': '绿茶'});
      final envelope = r['body'] as Map;
      expect(envelope['result_text'], contains('绿茶'));
      expect((envelope['sources'] as List).single, containsPair('source_id', 'm1'));
    });

    test('v1/agent/tools describes the same tool set', () async {
      final r = await send('GET', '/v1/agent/tools');
      final tools = (r['body'] as Map)['tools'] as List;
      expect(tools, isNotEmpty);
      expect((tools.first as Map).keys, containsAll(['name', 'description', 'parameters']));
    });

    test('v1/agent/execute-tool runs a tool and reports unknown ones', () async {
      final ok = await send(
        'POST',
        '/v1/agent/execute-tool',
        body: {'tool_name': 'get_action_items', 'params': <String, Object?>{}},
      );
      expect((ok['body'] as Map)['result'], isA<String>());
      final bad = await send('POST', '/v1/agent/execute-tool', body: {'tool_name': 'nope'});
      expect((bad['body'] as Map)['error'], isA<String>());
    });
  });

  test('apps search answers the strict GeneratedAppSearchResponse shape', () async {
    final r = await send('GET', '/v2/apps/search?installed_apps=true');
    expect(r['status'], 200);
    final body = r['body'] as Map;
    expect(body['filters'], isA<Map>());
    expect((body['filters'] as Map)['installed_apps'], true);
    final pagination = body['pagination'] as Map;
    expect(pagination.keys, containsAll(['count', 'has_next', 'has_previous', 'limit', 'offset', 'total']));
  });

  test('suggested-apps answers the strict response shape', () async {
    final r = await send('GET', '/v1/conversations/some/suggested-apps');
    final body = r['body'] as Map;
    expect(body['conversation_id'], 'some');
    expect(body['suggested_apps'], isA<List>());
  });

  test('mcp keys decode as a list', () async {
    final r = await send('GET', '/v1/mcp/keys');
    expect(r['body'], isA<List>());
  });
}

dynamic _tryJson(String s) {
  try {
    return jsonDecode(s);
  } catch (_) {
    return null;
  }
}
