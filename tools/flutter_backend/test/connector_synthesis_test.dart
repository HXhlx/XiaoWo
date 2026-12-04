import 'dart:convert';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/llm_client.dart';
import 'package:flutter_backend/src/provider_surfaces.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// Scripted LLM: returns [reply] as-is; records the prompt it saw.
class _FakeLlm implements LlmSurface {
  _FakeLlm(this.reply, {this.fail = false});

  final String reply;
  final bool fail;
  List<Map<String, String>>? last;

  @override
  Future<LlmReply> complete(List<Map<String, String>> messages, {String? model, double? temperature}) async {
    last = messages;
    if (fail) throw LlmException('no route', noRoute: true);
    return LlmReply(content: reply, model: 'fake');
  }

  @override
  Stream<String> stream(List<Map<String, String>> messages, {String? model, double? temperature}) async* {
    yield reply;
  }
}

Future<Handler> _api(_FakeLlm llm) async {
  final db = LocalDb.inMemory();
  await db.migrate();
  return Api(db, llm: llm).handler;
}

Future<Map<String, dynamic>> _synthesize(Handler h, Map<String, dynamic> body) async {
  final req = Request(
    'POST',
    Uri.parse('http://localhost/v1/connectors/synthesize'),
    body: jsonEncode(body),
    headers: {'content-type': 'application/json'},
  );
  final res = await h(req);
  return jsonDecode(await res.readAsString()) as Map<String, dynamic>;
}

void main() {
  test('returns memories + tasks + profile in the ConnectorSynthesisResponse shape', () async {
    final reply =
        '好的。```json\n'
        '{"memories": ["用户在准备 Q3 演示"], '
        '"tasks": [{"description": "准备演示", "priority": "high", "due_at": "2026-08-11T09:00:00Z"}, '
        '{"description": "发邮件", "priority": "urgent", "due_at": ""}], '
        '"profile": "工程经理"}\n```';
    final fake = _FakeLlm(reply);
    final body = await _synthesize(await _api(fake), {
      'source': 'calendar',
      'items': ['[10:00] 周会 | With: 张三'],
      'existing_memories': ['用户喜欢绿茶'],
    });
    expect(body['memories'], ['用户在准备 Q3 演示']);
    final tasks = body['tasks'] as List;
    expect(tasks[0], {'description': '准备演示', 'priority': 'high', 'due_at': '2026-08-11T09:00:00Z'});
    // Unknown priority falls back to medium; empty due_at is omitted.
    expect(tasks[1], {'description': '发邮件', 'priority': 'medium'});
    expect(body['profile'], '工程经理');
    // Prompts carried source and existing memories.
    expect(fake.last!.first['content'], contains('calendar'));
    expect(fake.last!.last['content'], contains('用户喜欢绿茶'));
    expect(fake.last!.last['content'], contains('周会'));
  });

  test('empty items short-circuit without an LLM call', () async {
    final fake = _FakeLlm('{}');
    final body = await _synthesize(await _api(fake), {
      'source': 'gmail',
      'items': ['', '  '],
    });
    expect(body, {'memories': <Object>[], 'tasks': <Object>[], 'profile': ''});
    expect(fake.last, isNull);
  });

  test('prose-only reply yields an empty synthesis, not an error', () async {
    final body = await _synthesize(await _api(_FakeLlm('我无法整理这些条目。')), {
      'source': 'notes',
      'items': ['买牛奶'],
    });
    expect(body['memories'], isEmpty);
    expect(body['tasks'], isEmpty);
    expect(body['profile'], '');
  });

  test('LLM failure fails open with an empty synthesis', () async {
    final body = await _synthesize(await _api(_FakeLlm('', fail: true)), {
      'source': 'calendar',
      'items': ['[10:00] 周会'],
    });
    expect(body, {'memories': <Object>[], 'tasks': <Object>[], 'profile': ''});
  });
}
