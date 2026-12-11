import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:omi/backend/http/api/chat_sessions.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/schema/message.dart';

// D-B6d-3: the embedded backend returned user turns with `sender: user` while
// MessageSender only knows ai/human, so a single history page threw and the
// chat spun forever. These pin the contract (human/ai) and the tolerance that
// keeps an old `user` row from blanking the page.

Map<String, dynamic> _row(String id, String sender, String text) => {
      'id': id,
      'created_at': '2026-01-01T00:00:00Z',
      'text': text,
      'sender': sender,
      'type': 'text',
    };

ChatSessionsApi _apiReturning(String body) => ChatSessionsApi(
      baseUrl: 'https://example.invalid/',
      send: (_) async => http.Response.bytes(utf8.encode(body), 200),
    );

void main() {
  test('a page shaped like the backend sends decodes without throwing', () async {
    // Exactly what GET /v2/messages now returns: human for user, ai for reply.
    final body = jsonEncode([
      _row('m1', 'human', '你好'),
      _row('m2', 'ai', '你好，我是小蜗。'),
    ]);
    final result = await _apiReturning(body).messages('s1') as ApiSuccess<List<ServerMessage>>;
    expect(result.data.map((m) => m.sender), [MessageSender.human, MessageSender.ai]);
    expect(result.rejectedRows, 0);
  });

  test('a stored legacy `user` row still decodes as human, not an error', () async {
    final body = jsonEncode([_row('legacy', 'user', '旧问题')]);
    final result = await _apiReturning(body).messages('s1') as ApiSuccess<List<ServerMessage>>;
    expect(result.data.single.sender, MessageSender.human);
    expect(result.rejectedRows, 0);
  });

  test('MessageSender.fromWire maps the contract and tolerates the rest', () {
    expect(MessageSender.fromWire('ai'), MessageSender.ai);
    expect(MessageSender.fromWire('human'), MessageSender.human);
    expect(MessageSender.fromWire('user'), MessageSender.human);
    expect(MessageSender.fromWire('something-unexpected'), MessageSender.human);
  });
}
