import 'dart:convert';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/mcp_client.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// A fake MCP server answering JSON-RPC over Streamable HTTP. `tools` is what
/// `tools/list` returns; `calls` records `tools/call` arguments.
class _FakeMcp {
  _FakeMcp({this.tools = const [], this.failTools = false, this.oauth = false});

  final List<Map<String, dynamic>> tools;
  final bool failTools;
  final bool oauth;
  final calls = <({String name, Map<String, dynamic> args})>[];
  int _sessions = 0;

  late final http.Client client = MockClient((req) async {
    if (oauth) return http.Response('', 401);
    final body = jsonDecode(req.body) as Map<String, dynamic>;
    final method = body['method'] as String;
    final id = body['id'];
    Map<String, dynamic> result(Object? r) => {'jsonrpc': '2.0', 'id': id, 'result': r};
    if (method == 'initialize') {
      _sessions++;
      return http.Response(
        jsonEncode(result({'protocolVersion': '2025-06-18', 'capabilities': <String, Object?>{}})),
        200,
        headers: {'content-type': 'application/json', 'mcp-session-id': 'sess-$_sessions'},
      );
    }
    if (method.startsWith('notifications/')) return http.Response('', 202);
    if (method == 'tools/list') {
      if (failTools) {
        return http.Response(
          jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'error': {'message': '工具爆了'},
          }),
          200,
        );
      }
      return http.Response(jsonEncode(result({'tools': tools})), 200, headers: {'content-type': 'application/json'});
    }
    if (method == 'tools/call') {
      final params = body['params'] as Map<String, dynamic>;
      calls.add((name: params['name'] as String, args: Map<String, dynamic>.from(params['arguments'] as Map)));
      return http.Response(
        jsonEncode(
          result({
            'content': [
              {'type': 'text', 'text': '结果=${jsonEncode(params['arguments'])}'},
            ],
            'isError': false,
          }),
        ),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    return http.Response('', 400);
  });
}

Future<McpSession> _session(_FakeMcp fake) => McpSession.connect(Uri.parse('http://mcp.test'), client: fake.client);

Future<Handler> _api({McpConnector? connector, _FakeMcp? fake}) async {
  final db = LocalDb.inMemory();
  await db.migrate();
  return Api(db, mcpConnector: connector ?? ((_) => _session(fake!))).handler;
}

Future<Map<String, dynamic>> _send(Handler h, String method, String path, {Map<String, dynamic>? body}) async {
  final req = Request(
    method,
    Uri.parse('http://localhost$path'),
    body: body == null ? null : jsonEncode(body),
    headers: {'content-type': 'application/json'},
  );
  final res = await h(req);
  final text = await res.readAsString();
  return {'status': res.statusCode, 'body': text.isEmpty ? null : jsonDecode(text)};
}

void main() {
  group('McpSession transport', () {
    test('initialize + tools/list reads the tool schema', () async {
      final fake = _FakeMcp(
        tools: [
          {
            'name': 'weather',
            'description': '查天气',
            'inputSchema': {
              'type': 'object',
              'properties': {
                'city': {'type': 'string'},
              },
            },
          },
        ],
      );
      final session = await _session(fake);
      final tools = await session.listTools();
      expect(tools.single.name, 'weather');
      expect(tools.single.description, '查天气');
      expect(tools.single.inputSchema['properties'], contains('city'));
      session.close();
    });

    test('callTool returns concatenated text blocks', () async {
      final fake = _FakeMcp();
      final session = await _session(fake);
      final text = await session.callTool('weather', {'city': '北京'});
      expect(text, contains('北京'));
      expect(fake.calls.single.name, 'weather');
      session.close();
    });

    test('an SSE reply body decodes the JSON-RPC frame', () async {
      final client = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        final id = body['id'];
        if (body['method'] == 'initialize') {
          return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': <String, Object?>{}}), 200);
        }
        if ((body['method'] as String).startsWith('notifications/')) return http.Response('', 202);
        return http.Response(
          'event: message\ndata: ${jsonEncode({
            'jsonrpc': '2.0',
            'id': id,
            'result': {'tools': <Object>[]},
          })}\n\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      });
      final session = await McpSession.connect(Uri.parse('http://mcp.test'), client: client);
      expect(await session.listTools(), isEmpty);
      session.close();
    });

    test('OAuth-gated server raises McpException', () async {
      final fake = _FakeMcp(oauth: true);
      await expectLater(_session(fake), throwsA(isA<McpException>()));
    });
  });

  group('POST v1/apps/mcp', () {
    test('registers the server, returns tool names, appears as an app', () async {
      final fake = _FakeMcp(
        tools: [
          {
            'name': 'weather',
            'description': '查天气',
            'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
          },
          {
            'name': 'time',
            'description': '报时',
            'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
          },
        ],
      );
      final h = await _api(fake: fake);
      final r = await _send(h, 'POST', '/v1/apps/mcp', body: {'name': '我的 MCP', 'mcp_server_url': 'http://mcp.test'});
      expect(r['status'], 200);
      final body = r['body'] as Map<String, dynamic>;
      expect(body['requires_oauth'], false);
      expect(body['tools_count'], 2);
      expect((body['tool_names'] as List).toSet(), {'weather', 'time'});
      final id = body['app_id'] as String;

      final detail = await _send(h, 'GET', '/v1/apps/$id');
      expect(detail['status'], 200);
      final app = detail['body'] as Map<String, dynamic>;
      expect(app['status'], 'approved');
      expect(app['enabled'], true);
      expect((app['chat_tools'] as List).length, 2);
      expect(((app['external_integration'] as Map)['mcp_server_url']), 'http://mcp.test');

      final listed = await _send(h, 'GET', '/v1/apps');
      expect((listed['body'] as List).map((a) => (a as Map)['id']), contains(id));
    });

    test('a server that errors on tools/list registers nothing and says why', () async {
      final fake = _FakeMcp(failTools: true);
      final h = await _api(fake: fake);
      final r = await _send(h, 'POST', '/v1/apps/mcp', body: {'mcp_server_url': 'http://mcp.test'});
      expect(r['status'], 200);
      expect((r['body'] as Map)['error'], contains('工具爆了'));
      final apps = (await _send(h, 'GET', '/v1/apps'))['body'] as List;
      expect(apps.where((a) => (a as Map)['category'] == 'external'), isEmpty);
    });

    test('missing url is a 400', () async {
      final h = await _api(fake: _FakeMcp());
      expect((await _send(h, 'POST', '/v1/apps/mcp', body: {'name': 'x'}))['status'], 400);
    });

    test('delete removes a registered app', () async {
      final fake = _FakeMcp(
        tools: [
          {
            'name': 't',
            'description': 'd',
            'inputSchema': {'type': 'object', 'properties': <String, Object?>{}},
          },
        ],
      );
      final h = await _api(fake: fake);
      final body =
          ((await _send(h, 'POST', '/v1/apps/mcp', body: {'mcp_server_url': 'http://mcp.test'}))['body']) as Map;
      final id = body['app_id'] as String;
      expect((await _send(h, 'DELETE', '/v1/apps/$id'))['status'], 200);
      expect((await _send(h, 'GET', '/v1/apps/$id'))['status'], 404);
    });
  });
}
