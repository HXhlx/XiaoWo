import 'dart:convert';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

void main() {
  late LocalDb db;
  late Handler handler;

  Future<Map<String, dynamic>> send(String method, String path, {Object? body}) async {
    final req = Request(method, Uri.parse('http://localhost$path'),
        body: body == null ? null : jsonEncode(body),
        headers: {'content-type': 'application/json'});
    final res = await handler(req);
    final text = await res.readAsString();
    return {
      'status': res.statusCode,
      'body': text.isEmpty ? null : _tryJson(text),
    };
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
      '/v1/mcp',
      '/v1/mobile/feedback',
    ]) {
      expect((await send('GET', p))['status'], 200, reason: p);
    }
  });

  test('conversation summary defaults without a transcript', () async {
    final created = await send('POST', '/v1/conversations/from-segments', body: {
      'transcript_segments': [
        {'text': 'a', 'is_user': true, 'start': 0.0, 'end': 1.0},
      ],
    });
    final id = ((created['body'] as Map)['id']) as String;
    expect((await send('GET', '/v1/conversations/$id/segments/text'))['status'], 200);
    expect((await send('GET', '/v1/conversations/$id/summary'))['status'], 200);
  });

  test('external sync + tools return 200', () async {
    expect((await send('GET', '/v1/sync/audio/x/urls'))['status'], 200);
    expect((await send('GET', '/v1/knowledge-graph'))['status'], 200);
    expect((await send('GET', '/v1/agent/tools'))['status'], 200);
  });

  // The chat drawer decodes these two bodies with the generated
  // `AppSearchResponse` / `ChannelLinksResponse`, which require `filters` +
  // `pagination` and a `links` list. Stubs missing them answered 200 but made
  // the drawer report that the chat apps could not be loaded.
  test('apps search answers the client contract with chat-capable apps', () async {
    final res = await send('GET', '/v2/apps/search?installed_apps=true&offset=0&limit=100');
    expect(res['status'], 200);
    final body = res['body'] as Map<String, dynamic>;
    final filters = body['filters'] as Map<String, dynamic>;
    expect(filters['sort'], isA<String>());
    final pagination = body['pagination'] as Map<String, dynamic>;
    for (final key in ['total', 'count', 'offset', 'limit', 'hasNext', 'hasPrevious']) {
      expect(pagination.containsKey(key), isTrue, reason: key);
    }
    final data = body['data'] as List;
    expect(data, isNotEmpty);
    expect(
      data.any((app) => ((app as Map)['capabilities'] as List).contains('persona')),
      isTrue,
      reason: 'the drawer keeps only chat/persona apps',
    );
  });

  test('messaging links answers the client contract', () async {
    final res = await send('GET', '/v1/messaging/links');
    expect(res['status'], 200);
    final body = res['body'] as Map<String, dynamic>;
    expect(body['links'], isEmpty);
    expect(body['availability'], isA<Map<String, dynamic>>());
  });
}

dynamic _tryJson(String s) {
  try {
    return jsonDecode(s);
  } catch (_) {
    return null;
  }
}