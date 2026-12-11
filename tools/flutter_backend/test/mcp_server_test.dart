import 'dart:convert';

import 'package:flutter_backend/src/db.dart';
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
    return {'status': res.statusCode, 'body': text.isEmpty ? null : jsonDecode(text)};
  }

  Future<Map<String, dynamic>> rpc(String method, {Object? params, Object? id = 1}) =>
      send('POST', '/v1/mcp', body: {'jsonrpc': '2.0', 'id': id, 'method': method, 'params': ?params});

  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
    handler = Api(db).handler;
  });

  tearDown(() => db.close());

  test('initialize reports serverInfo and tools capability', () async {
    final res = await rpc('initialize', params: {'protocolVersion': '2025-11-25'});
    expect(res['status'], 200);
    final result = (res['body'] as Map)['result'] as Map;
    expect((result['serverInfo'] as Map)['name'], 'xiaowo');
    expect((result['capabilities'] as Map)['tools'], isNotNull);
    expect(result['protocolVersion'], '2025-11-25');
    expect((res['body'] as Map)['id'], 1);
  });

  test('tools/list returns the agent tool set with schemas', () async {
    final res = await rpc('tools/list');
    final tools = ((res['body'] as Map)['result'] as Map)['tools'] as List;
    expect(tools.length, 6);
    for (final t in tools) {
      expect((t as Map)['name'], isA<String>());
      expect(t['description'], isA<String>());
      expect(t['inputSchema'], isA<Map>());
    }
  });

  test('tools/call runs a tool and returns text content', () async {
    final res = await rpc('tools/call', params: {'name': 'get_action_items', 'arguments': <String, dynamic>{}});
    final result = (res['body'] as Map)['result'] as Map;
    final content = result['content'] as List;
    expect(content, hasLength(1));
    final text = (content.first as Map)['text'];
    expect(text, isA<String>());
    expect(text, isNotEmpty);
  });

  test('tools/call on an unknown tool is an invalid-params error', () async {
    final res = await rpc('tools/call', params: {'name': 'nope', 'arguments': <String, dynamic>{}});
    expect(res['status'], 200);
    expect(((res['body'] as Map)['error'] as Map)['code'], -32602);
  });

  test('unknown method is method-not-found', () async {
    final res = await rpc('does/not/exist');
    expect(((res['body'] as Map)['error'] as Map)['code'], -32601);
  });

  test('notification without id answers 200 with no error', () async {
    final res = await send('POST', '/v1/mcp', body: {'jsonrpc': '2.0', 'method': 'notifications/initialized'});
    expect(res['status'], 200);
    expect((res['body'] as Map)['error'], isNull);
  });

  test('non-POST is 405', () async {
    expect((await send('GET', '/v1/mcp'))['status'], 405);
  });

  test('tool calls are repeatable', () async {
    final a = await rpc('tools/call', params: {'name': 'get_memories', 'arguments': <String, dynamic>{}});
    final b = await rpc('tools/call', params: {'name': 'get_memories', 'arguments': <String, dynamic>{}});
    expect(((a['body'] as Map)['result'] as Map)['content'], ((b['body'] as Map)['result'] as Map)['content']);
  });
}
