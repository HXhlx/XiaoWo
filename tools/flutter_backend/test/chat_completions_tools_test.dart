import 'dart:convert';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/llm_client.dart';
import 'package:flutter_backend/src/openai_tools.dart';
import 'package:flutter_backend/src/provider_surfaces.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// Scripted LLM: `complete` returns [text] as-is, `stream` yields it in two
/// halves so the stream path accumulates the reply like real token deltas.
class _FakeLlm implements LlmSurface {
  _FakeLlm(this.text);

  final String text;
  List<Map<String, String>>? lastMessages;
  double? lastTemperature;

  @override
  Future<LlmReply> complete(List<Map<String, String>> messages, {String? model, double? temperature}) async {
    lastMessages = messages;
    lastTemperature = temperature;
    return LlmReply(content: text, model: 'fake-model');
  }

  @override
  Stream<String> stream(List<Map<String, String>> messages, {String? model, double? temperature}) async* {
    lastMessages = messages;
    lastTemperature = temperature;
    final mid = text.length ~/ 2;
    yield text.substring(0, mid);
    yield text.substring(mid);
  }
}

const _tools = [
  {
    'type': 'function',
    'function': {
      'name': 'get_memories',
      'description': '查询用户记忆',
      'parameters': {
        'type': 'object',
        'properties': {
          'limit': {'type': 'integer'},
        },
      },
    },
  },
];

// Prose noise around the tool-call JSON, and arguments as an escaped JSON
// string — the exact reply shape the protocol prompt asks the model for.
const _toolCallText = '好的，我来查询。{"tool_calls":[{"function":{"name":"get_memories","arguments":"{\\"limit\\":5}"}}]}';

Future<Handler> _api(_FakeLlm llm) async {
  final db = LocalDb.inMemory();
  await db.migrate();
  return Api(db, llm: llm).handler;
}

Future<Map<String, dynamic>> _post(Handler handler, Map<String, dynamic> body) async {
  final req = Request(
    'POST',
    Uri.parse('http://localhost/v2/chat/completions'),
    body: jsonEncode(body),
    headers: {'content-type': 'application/json'},
  );
  final res = await handler(req);
  final text = await res.readAsString();
  return {'status': res.statusCode, 'body': text.isEmpty ? null : jsonDecode(text)};
}

Future<String> _postStream(Handler handler, Map<String, dynamic> body) async {
  final req = Request(
    'POST',
    Uri.parse('http://localhost/v2/chat/completions'),
    body: jsonEncode({...body, 'stream': true}),
    headers: {'content-type': 'application/json'},
  );
  return (await handler(req)).readAsString();
}

List<Map<String, dynamic>> _sseEvents(String raw) => [
  for (final line in raw.split('\n\n'))
    if (line.startsWith('data: ')) jsonDecode(line.substring('data: '.length)) as Map<String, dynamic>,
];

Map<String, dynamic> _firstChoice(Map<String, dynamic> chunk) =>
    (chunk['choices'] as List).first as Map<String, dynamic>;

void main() {
  test('non-stream tools reply with tool_calls JSON maps to OpenAI tool_calls', () async {
    final fake = _FakeLlm(_toolCallText);
    final r = await _post(await _api(fake), {
      'model': 'omi-structured',
      'temperature': 0.3,
      'messages': [
        {'role': 'user', 'content': '帮我查5条记忆'},
      ],
      'tools': _tools,
    });
    expect(r['status'], 200);
    final body = r['body'] as Map<String, dynamic>;
    expect(body['object'], 'chat.completion');
    final choice = _firstChoice(body);
    expect(choice['finish_reason'], 'tool_calls');
    final message = choice['message'] as Map<String, dynamic>;
    expect(message['content'], isNull);
    final call = (message['tool_calls'] as List).single as Map<String, dynamic>;
    expect(call['type'], 'function');
    expect(call['id'] as String, startsWith('call_')); // id omitted by the model → generated
    final fn = call['function'] as Map<String, dynamic>;
    expect(fn['name'], 'get_memories');
    expect(jsonDecode(fn['arguments'] as String), {'limit': 5});
    // Protocol prompt landed as the leading system message; temperature passed through.
    expect(fake.lastMessages!.first['role'], 'system');
    expect(fake.lastMessages!.first['content'], contains('get_memories'));
    expect(fake.lastMessages!.last['content'], '帮我查5条记忆');
    expect(fake.lastTemperature, 0.3);
  });

  test('non-stream tools with a natural-language reply stays a stop completion', () async {
    final r = await _post(await _api(_FakeLlm('今天天气不错，适合出门散步。')), {
      'messages': [
        {'role': 'user', 'content': '你好'},
      ],
      'tools': _tools,
    });
    final body = r['body'] as Map<String, dynamic>;
    final choice = _firstChoice(body);
    expect(choice['finish_reason'], 'stop');
    final message = choice['message'] as Map<String, dynamic>;
    expect(message.containsKey('tool_calls'), isFalse);
    expect(message['content'], '今天天气不错，适合出门散步。');
  });

  test('stream tools appends a tool_calls delta and a tool_calls finish chunk', () async {
    final raw = await _postStream(await _api(_FakeLlm(_toolCallText)), {
      'messages': [
        {'role': 'user', 'content': '帮我查记忆'},
      ],
      'tools': _tools,
    });
    final events = _sseEvents(raw);
    expect(events, isNotEmpty);
    // Content deltas first, reassembling the scripted reply.
    final content = events
        .map(_firstChoice)
        .where((c) => (c['delta'] as Map).containsKey('content'))
        .map((c) => (c['delta'] as Map)['content'])
        .join();
    expect(content, _toolCallText);
    // Then one tool_calls delta chunk in the OpenAI streaming shape.
    final toolChunks = events.map(_firstChoice).where((c) => (c['delta'] as Map).containsKey('tool_calls')).toList();
    expect(toolChunks, hasLength(1));
    final delta = toolChunks.single['delta'] as Map;
    final call = (delta['tool_calls'] as List).single as Map<String, dynamic>;
    expect(call['index'], 0);
    expect(call['type'], 'function');
    expect(call['id'] as String, startsWith('call_'));
    expect((call['function'] as Map)['name'], 'get_memories');
    // And the terminal chunk carries the tool_calls finish reason.
    expect(_firstChoice(events.last)['finish_reason'], 'tool_calls');
  });

  test('no tools keeps the legacy non-stream shape', () async {
    final fake = _FakeLlm('普通回答');
    final r = await _post(await _api(fake), {
      'messages': [
        {'role': 'user', 'content': '你好'},
      ],
      'temperature': 0.7,
    });
    expect(r['status'], 200);
    final body = r['body'] as Map<String, dynamic>;
    expect(body['object'], 'chat.completion');
    final choice = _firstChoice(body);
    expect(choice['finish_reason'], 'stop');
    final message = choice['message'] as Map<String, dynamic>;
    expect(message['content'], '普通回答');
    expect(message.containsKey('tool_calls'), isFalse);
    // No protocol system message injected; temperature still passes through.
    expect(fake.lastMessages, [
      {'role': 'user', 'content': '你好'},
    ]);
    expect(fake.lastTemperature, 0.7);
  });

  test('no tools stream keeps the legacy content-only chunks', () async {
    final raw = await _postStream(await _api(_FakeLlm('你好呀')), {
      'messages': [
        {'role': 'user', 'content': 'hi'},
      ],
    });
    final events = _sseEvents(raw);
    expect(events, hasLength(2)); // two halves of the scripted reply, nothing appended
    expect(events.map(_firstChoice).map((c) => (c['delta'] as Map)['content']).join(), '你好呀');
    expect(events.map(_firstChoice).every((c) => c['finish_reason'] == null), isTrue);
  });

  test('tool and tool_calls messages map onto the plain-text surface', () async {
    final fake = _FakeLlm(_toolCallText);
    await _post(await _api(fake), {
      'messages': [
        {'role': 'user', 'content': '帮我查记忆'},
        {
          'role': 'assistant',
          'content': null,
          'tool_calls': [
            {
              'id': 'call_1',
              'type': 'function',
              'function': {'name': 'get_memories', 'arguments': '{}'},
            },
          ],
        },
        {'role': 'tool', 'content': '查询到5条记忆'},
      ],
      'tools': _tools,
    });
    // system protocol + user + assistant-as-JSON + prefixed tool turn.
    expect(fake.lastMessages!.map((m) => m['role']).toList(), ['system', 'user', 'assistant', 'user']);
    expect(fake.lastMessages![2]['content'], contains('call_1'));
    expect(fake.lastMessages![3]['content'], contains('工具结果'));
    expect(fake.lastMessages![3]['content'], contains('查询到5条记忆'));
  });

  test('toolsProtocolPrompt lists tools and honors forced tool_choice', () {
    final prompt = toolsProtocolPrompt(
      _tools,
      toolChoice: {
        'type': 'function',
        'function': {'name': 'get_memories'},
      },
    );
    expect(prompt, contains('get_memories'));
    expect(prompt, contains('查询用户记忆'));
    expect(prompt, contains('tool_calls'));
    expect(prompt, contains('必须调用函数 get_memories'));
    expect(toolsProtocolPrompt(_tools, toolChoice: 'none'), contains('不要调用任何工具'));
    expect(toolsProtocolPrompt(_tools, toolChoice: 'auto'), isNot(contains('必须调用')));
  });

  test('parseToolCalls: noisy JSON, generated id, stringified object arguments', () {
    final calls = parseToolCalls('好的。{"tool_calls":[{"function":{"name":"f","arguments":"{\\"a\\":1}"}}]} 完成');
    expect(calls, isNotNull);
    final call = calls!.single;
    expect(call['id'] as String, startsWith('call_')); // id absent → generated
    expect(call['function']['name'], 'f');
    expect(call['function']['arguments'], '{"a":1}');
  });

  test('parseToolCalls: keeps an explicit id and object arguments become a JSON string', () {
    final calls = parseToolCalls(
      '{"tool_calls":[{"id":"call_abc","function":{"name":"f","arguments":{"a":1}}},'
      '{"id":"call_def","function":{"name":"g"}}]}',
    );
    expect(calls, hasLength(2));
    expect(calls![0]['id'], 'call_abc');
    expect(calls[0]['function']['arguments'], '{"a":1}');
    expect(calls[1]['id'], 'call_def');
    expect(calls[1]['function']['arguments'], '{}'); // absent arguments default to {}
  });

  test('parseToolCalls: natural language, bad JSON and empty arrays yield null', () {
    expect(parseToolCalls('直接回答你'), isNull);
    expect(parseToolCalls('{"tool_calls": 不好}'), isNull);
    expect(parseToolCalls('not json at all'), isNull);
    expect(parseToolCalls('{"tool_calls":[]}'), isNull);
    expect(parseToolCalls('{"tool_calls":[{"function":{"name":""}}]}'), isNull); // empty name is not a call
  });
}
