import 'dart:convert';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/device_tools.dart';
import 'package:flutter_backend/src/llm_client.dart';
import 'package:flutter_backend/src/provider_surfaces.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// Scripted LlmSurface: each `stream` call yields the next scripted reply as
/// one delta and records the message list it was asked with.
class _ScriptedLlm implements LlmSurface {
  _ScriptedLlm(this.replies);

  final List<String> replies;
  final calls = <List<Map<String, String>>>[];

  @override
  Future<LlmReply> complete(List<Map<String, String>> messages, {String? model, double? temperature}) async {
    calls.add(_copy(messages));
    if (calls.length > replies.length) {
      throw LlmException('script exhausted: asked for round ${calls.length}');
    }
    return LlmReply(content: replies[calls.length - 1]);
  }

  @override
  Stream<String> stream(List<Map<String, String>> messages, {String? model, double? temperature}) async* {
    calls.add(_copy(messages));
    if (calls.length > replies.length) {
      throw LlmException('script exhausted: asked for round ${calls.length}');
    }
    yield replies[calls.length - 1];
  }

  static List<Map<String, String>> _copy(List<Map<String, String>> messages) => [
    for (final m in messages) Map<String, String>.from(m),
  ];
}

void main() {
  late LocalDb db;

  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
  });
  tearDown(() => db.close());

  Handler boot(_ScriptedLlm llm, {Duration? timeout}) => Api(db, llm: llm, deviceToolTimeout: timeout).handler;

  Request post(String path, Object body) => Request(
    'POST',
    Uri.parse('http://localhost$path'),
    body: jsonEncode(body),
    headers: {'content-type': 'application/json'},
  );

  test('v2/messages with device_tools runs the client tool loop end to end', () async {
    final llm = _ScriptedLlm(['{"tool":"search_contacts","arguments":{"query":"张"}}', '张三的号码是 13800000000。']);
    final handler = boot(llm);
    final res = await handler(
      post('/v2/messages?chat_session_id=s1', {
        'text': '张三的号码是多少',
        'device_tools': ['search_contacts', 'propose_message'],
      }),
    );
    expect(res.statusCode, 200);

    // Read the SSE stream line by line; when the tool frame lands, answer it
    // through the result route — the stream is parked on that await.
    final frames = <String>[];
    var answered = false;
    await for (final line in res.read().cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) continue;
      frames.add(line);
      if (line.startsWith('tool: ') && !answered) {
        answered = true;
        final payload = jsonDecode(utf8.decode(base64Decode(line.substring('tool: '.length)))) as Map<String, dynamic>;
        expect(payload['tool'], 'search_contacts');
        expect(payload['arguments'], {'query': '张'});
        final callId = payload['call_id'] as String;
        expect(callId, isNotEmpty);
        final r = await handler(
          post('/v2/messages/device-tool/$callId/result', {
            'result': {
              'ok': true,
              'contacts': [
                {'name': '张三', 'phone': '13800000000'},
              ],
            },
          }),
        );
        expect(r.statusCode, 200, reason: await r.readAsString());
      }
    }

    // Frame order: the tool-call round streams as data, then the tool frame,
    // then the final answer's data frames, then message:/done:.
    final prefixes = [for (final f in frames) f.substring(0, f.indexOf(': '))];
    expect(prefixes.first, 'data');
    final toolAt = prefixes.indexOf('tool');
    expect(toolAt, greaterThan(0));
    expect(prefixes.indexOf('data', toolAt + 1), greaterThan(toolAt));
    expect(prefixes.last, 'done');
    expect(prefixes[prefixes.length - 2], 'message');

    // The persisted assistant turn is the final round's text.
    final messageFrame = frames.firstWhere((f) => f.startsWith('message: '));
    final wire = jsonDecode(utf8.decode(base64Decode(messageFrame.substring('message: '.length))));
    expect(wire['text'], '张三的号码是 13800000000。');

    // The second round was asked with the tool result as a user message,
    // and the first round's system prompt carried the tool protocol.
    expect(llm.calls, hasLength(2));
    expect(llm.calls.first.first['content'], contains('search_contacts'));
    final fedBack = llm.calls[1].last;
    expect(fedBack['role'], 'user');
    expect(fedBack['content'], contains('工具 search_contacts 返回'));
    expect(fedBack['content'], contains('张三'));

    final history = await handler(Request('GET', Uri.parse('http://localhost/v2/messages?chat_session_id=s1')));
    final list = jsonDecode(await history.readAsString()) as List;
    expect(list, hasLength(2));
    expect((list[0] as Map)['text'], '张三的号码是多少');
    expect((list[1] as Map)['text'], '张三的号码是 13800000000。');
  });

  test('an Android client declaring read_screen gets it in the tool table and answered (D-B6-2)', () async {
    // Before D-B6-2 the catalog held only search_contacts/propose_message;
    // `_sendChatMessage` dropped `read_screen`, so the model was never offered
    // it and never emitted a tool frame — the screen-reading feature was dead
    // on a real phone. The Android client's declared list is exactly these two.
    final llm = _ScriptedLlm([
      '{"tool":"read_screen","arguments":{}}',
      '屏幕上是微信聊天列表，3 个未读。',
    ]);
    final handler = boot(llm);
    final res = await handler(
      post('/v2/messages?chat_session_id=s2', {
        'text': '读一下屏幕',
        'device_tools': ['read_screen', 'open_accessibility_settings'],
      }),
    );
    expect(res.statusCode, 200);

    final frames = <String>[];
    var toolFrame = <String, dynamic>{};
    await for (final line in res.read().cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) continue;
      frames.add(line);
      if (line.startsWith('tool: ')) {
        toolFrame = jsonDecode(utf8.decode(base64Decode(line.substring('tool: '.length)))) as Map<String, dynamic>;
        // The accessibility service is off: the app answers as N designed.
        final callId = toolFrame['call_id'] as String;
        final r = await handler(
          post('/v2/messages/device-tool/$callId/result', {
            'result': {
              'ok': false,
              'reason': 'accessibility_disabled',
              'error': 'not enabled',
              'next_tool': 'open_accessibility_settings',
            },
          }),
        );
        expect(r.statusCode, 200, reason: await r.readAsString());
      }
    }

    // Both declared tools reached the model's tool protocol.
    expect(llm.calls.first.first['content'], contains('read_screen'));
    expect(llm.calls.first.first['content'], contains('open_accessibility_settings'));

    // The model asked to read the screen and the client was handed that call.
    expect(toolFrame['tool'], 'read_screen');

    // The disabled result was fed back verbatim, so the model can route the
    // user to the settings page.
    expect(llm.calls, hasLength(2));
    final fedBack = llm.calls[1].last;
    expect(fedBack['role'], 'user');
    expect(fedBack['content'], contains('工具 read_screen 返回'));
    expect(fedBack['content'], contains('accessibility_disabled'));
    expect(fedBack['content'], contains('open_accessibility_settings'));
  });

  test('v2/messages without device_tools keeps the plain single-round stream', () async {
    final llm = _ScriptedLlm(['你好，我是小蜗。']);
    final handler = boot(llm);
    final res = await handler(post('/v2/messages', {'text': '你好'}));
    expect(res.statusCode, 200);
    final text = await res.readAsString();
    expect(text, contains('data: '));
    expect(text, contains('done: '));
    expect(text, isNot(contains('tool: ')));
    expect(llm.calls, hasLength(1));
    expect(llm.calls.single.first['role'], 'system');
    expect(llm.calls.single.first['content'], isNot(contains('设备工具')));
  });

  test('a tool result that never arrives times out and the model still answers', () async {
    final llm = _ScriptedLlm(['{"tool":"search_contacts","arguments":{"query":"张"}}', '暂时没查到张三的号码。']);
    final handler = boot(llm, timeout: const Duration(milliseconds: 50));
    final res = await handler(
      post('/v2/messages', {
        'text': '张三的号码是多少',
        'device_tools': ['search_contacts'],
      }),
    );
    final text = await res.readAsString();
    expect(text, contains('tool: '));
    expect(text, contains('done: '));
    expect(text, contains('暂时没查到张三的号码。'));
    expect(text, isNot(contains('error: ')));

    // The stalled round was fed the timed-out result, not a dead stream.
    expect(llm.calls, hasLength(2));
    expect(llm.calls[1].last['content'], contains('timed_out'));

    // A late result POST for a stale id answers ok (idempotent).
    final late = await handler(
      post('/v2/messages/device-tool/00000000-0000-4000-8000-000000000000/result', {
        'result': {'ok': true},
      }),
    );
    expect(jsonDecode(await late.readAsString()), {'status': 'ok'});
  });

  group('parseToolCall', () {
    test('parses a strict one-line call', () {
      expect(parseToolCall('{"tool":"search_contacts","arguments":{"query":"张"}}'), {
        'tool': 'search_contacts',
        'arguments': {'query': '张'},
      });
    });

    test('extracts the call from surrounding prose', () {
      const text = '我需要先查一下联系人。\n{"tool":"search_contacts","arguments":{"query":"张","limit":3}}\n请稍候';
      expect(parseToolCall(text), {
        'tool': 'search_contacts',
        'arguments': {'query': '张', 'limit': 3},
      });
    });

    test('braces inside JSON strings do not close the object', () {
      expect(parseToolCall('{"tool":"x","arguments":{"q":"a}b"}}'), {
        'tool': 'x',
        'arguments': {'q': 'a}b'},
      });
    });

    test('missing arguments degrade to an empty object', () {
      expect(parseToolCall('{"tool":"search_contacts"}'), {
        'tool': 'search_contacts',
        'arguments': <String, dynamic>{},
      });
    });

    test('bad JSON, a non-string tool, or plain prose is not a call', () {
      expect(parseToolCall('{broken'), isNull);
      expect(parseToolCall('{"tool": 1}'), isNull);
      expect(parseToolCall('{"arguments":{}}'), isNull);
      expect(parseToolCall('你好，我是小蜗。'), isNull);
    });
  });
}
