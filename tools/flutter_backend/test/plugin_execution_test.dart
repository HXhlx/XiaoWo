import 'dart:convert';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/llm_client.dart';
import 'package:flutter_backend/src/provider_surfaces.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:flutter_backend/src/store.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// Scripted LLM: the notes prompt (`"action_items"`) returns meeting notes,
/// the memories prompt (`[`) returns []/facts, and any other prompt (an app
/// run) returns the distinctive text behind the prompt. The `meetingSummaries`
/// map lets a test script what each app returns.
class _ScriptedLlm implements LlmSurface {
  _ScriptedLlm({this.meetingSummaries = const {}});

  final Map<String, String> meetingSummaries;
  final List<String> appPrompts = [];

  @override
  Future<LlmReply> complete(List<Map<String, String>> messages, {String? model, double? temperature}) async {
    final system = messages.first['content'] ?? '';
    if (system.contains('"action_items"')) {
      return LlmReply(
        content: jsonEncode({
          'title': '周会',
          'overview': '讨论了排期。',
          'action_items': ['周五前提交报告'],
        }),
      );
    }
    if (system.startsWith('你是「')) {
      final name = _appName(system);
      final content = meetingSummaries[name] ?? '【$name】按名片执行的结果文本';
      appPrompts.add(system);
      return LlmReply(content: content);
    }
    return LlmReply(content: jsonEncode(<String>[]));
  }

  @override
  Stream<String> stream(List<Map<String, String>> messages, {String? model, double? temperature}) async* {}

  static String _appName(String prompt) {
    final start = prompt.indexOf('「');
    final end = prompt.indexOf('」');
    if (start < 0 || end <= start) return '';
    return prompt.substring(start + 1, end);
  }
}

void main() {
  late LocalDb db;
  late ConversationStore store;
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

  /// Creates one conversation from segments and returns its id.
  Future<String> seedConversation() async {
    final created = await send(
      'POST',
      '/v1/conversations/from-segments',
      body: {
        'transcript_segments': [
          {'text': '周五前要交报告', 'is_user': true, 'start': 0.0, 'end': 2.0},
        ],
      },
    );
    return (created['body'] as Map)['id'] as String;
  }

  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
    final llm = _ScriptedLlm(meetingSummaries: {'会议纪要': '会议纪要内容：周五前提交报告；张三跟进行动项。'});
    final api = Api(db, llm: llm);
    store = ConversationStore(db);
    handler = api.handler;
  });

  tearDown(() => db.close());

  test('store: enable toggles and enabledAppIds track persisted rows', () async {
    expect(store.enabledAppIds(), isNotEmpty, reason: 'seeded catalog marks meeting_summarizer enabled');
    store.setAppEnabled('meeting_summarizer', false);
    expect(store.enabledAppIds(), isNot(contains('meeting_summarizer')));
    store.setAppEnabled('meeting_summarizer', true);
    expect(store.enabledAppIds(), contains('meeting_summarizer'));
  });

  test('finalize produces apps_results + suggested apps, notes stay intact', () async {
    final id = await seedConversation();

    final fin = await send('POST', '/v1/conversations/$id/finalize');
    expect(fin['status'], 200);

    final detail = (await send('GET', '/v1/conversations/$id'))['body'] as Map;
    expect(detail['suggested_summarization_apps'], contains('meeting_summarizer'));

    final appResults = detail['apps_results'] as List;
    expect(appResults, hasLength(1), reason: 'persona app is not conversation_processing');
    final first = appResults.first as Map;
    expect(first['app_id'], 'meeting_summarizer');
    expect((first['content'] as String), isNotEmpty);

    // structured keeps the notes title even though apps_results was folded in.
    final structured = detail['structured'] as Map;
    expect(structured['title'], '周会');
    expect((structured['apps_results'] as List), hasLength(1));
  });

  test('reprocess?app_id=X updates that single app result', () async {
    final id = await seedConversation();
    await send('POST', '/v1/conversations/$id/finalize');

    final re = await send('POST', '/v1/conversations/$id/reprocess?app_id=meeting_summarizer');
    expect(re['status'], 200);
    final result = (re['body'] as Map)['app_result'] as Map;
    expect(result['app_id'], 'meeting_summarizer');
    expect((result['content'] as String), isNotEmpty);

    final detail = (await send('GET', '/v1/conversations/$id'))['body'] as Map;
    expect((detail['apps_results'] as List), hasLength(1));

    final unknown = await send('POST', '/v1/conversations/$id/reprocess?app_id=nope');
    expect(unknown['status'], 404);
  });

  test('enable/disable persist and gate which apps finalize runs', () async {
    await send('POST', '/v1/apps/disable?app_id=meeting_summarizer');
    expect(store.enabledAppIds(), isNot(contains('meeting_summarizer')));

    final id = await seedConversation();
    await send('POST', '/v1/conversations/$id/finalize');
    final detail = (await send('GET', '/v1/conversations/$id'))['body'] as Map;
    expect((detail['apps_results'] as List), isEmpty, reason: 'disabled app does not run');

    await send('POST', '/v1/apps/enable?app_id=meeting_summarizer');
    final re = await send('POST', '/v1/conversations/$id/reprocess');
    expect(re['status'], 200);
  });
}

dynamic _tryJson(String s) {
  try {
    return jsonDecode(s);
  } catch (_) {
    return null;
  }
}
