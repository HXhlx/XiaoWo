import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/device_tools.dart';
import 'package:flutter_backend/src/llm_client.dart';
import 'package:flutter_backend/src/provider_surfaces.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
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

/// Like [_ScriptedLlm] but every `complete` waits [delay] before answering, so
/// the keep-alive writer has time to emit comment frames (D-B13-3).
class _SlowLlm extends _ScriptedLlm {
  _SlowLlm(super.replies, this.delay);
  final Duration delay;

  @override
  Future<LlmReply> complete(List<Map<String, String>> messages, {String? model, double? temperature}) async {
    await Future<void>.delayed(delay);
    return super.complete(messages, model: model, temperature: temperature);
  }
}

/// An LlmSurface whose `complete` always throws — proves a failing tool round
/// surfaces the error frame without an unhandled Future error (D-B13-3, notes9).
class _FailingLlm implements LlmSurface {
  @override
  Future<LlmReply> complete(List<Map<String, String>> messages, {String? model, double? temperature}) async {
    throw LlmException('route down');
  }

  @override
  Stream<String> stream(List<Map<String, String>> messages, {String? model, double? temperature}) {
    throw LlmException('route down');
  }
}

void main() {
  late LocalDb db;
  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
  });
  tearDown(() => db.close());

  Handler boot(LlmSurface llm, {Duration? timeout, Duration? chatKeepAlive}) =>
      Api(db, llm: llm, deviceToolTimeout: timeout, chatKeepAlive: chatKeepAlive).handler;

  Request post(String path, Object body) => Request(
    'POST',
    Uri.parse('http://localhost$path'),
    body: jsonEncode(body),
    headers: {'content-type': 'application/json'},
  );

  group('PendingDeviceTools (D-B14-3)', () {
    test('a result POSTed after awaitResult starts still completes it', () async {
      // The phone POSTs its result ~0.1 s after the tool frame; the SSE stream
      // is parked in awaitResult by then. The old awaitResult removed the
      // completer first, so complete() found nothing and every round waited out
      // the full timeout even though the phone had answered. Now the entry
      // stays registered until the wait ends.
      final tools = PendingDeviceTools();
      tools.register('call-1');
      // Start the wait but do not await it yet (mirrors the stream parked on
      // its await while the POST lands).
      final wait = tools.awaitResult('call-1', const Duration(seconds: 2));
      final handed = tools.complete('call-1', {
        'ok': true,
        'screen': {'package': 'com.example'},
      });
      expect(handed, isTrue, reason: 'the completer was still registered when the POST landed');
      final result = await wait;
      expect(result['ok'], isTrue);
      expect((result['screen'] as Map)['package'], 'com.example');
    });

    test('a second POST for the same call is a no-op (late)', () async {
      final tools = PendingDeviceTools();
      tools.register('call-2');
      final wait = tools.awaitResult('call-2', const Duration(seconds: 2));
      expect(tools.complete('call-2', {'ok': true}), isTrue);
      expect(await wait, {'ok': true});
      expect(tools.complete('call-2', {'ok': false}), isFalse, reason: 'a late POST after delivery is ignored');
    });

    test('awaitResult past the timeout throws and the entry is gone', () async {
      final tools = PendingDeviceTools();
      tools.register('call-3');
      await expectLater(
        tools.awaitResult('call-3', const Duration(milliseconds: 10)),
        throwsA(isA<TimeoutException>()),
      );
      expect(tools.complete('call-3', {'ok': true}), isFalse, reason: 'a POST after the timeout is late');
    });
  });

  test('socket: a screen question answers within the timeout when the phone POSTs ~100ms in (D-B14-3)', () async {
    // The app boots the backend on a loopback port (embedded.dart) and talks to
    // it over real HTTP/SSE. Read the stream with `listen` (never `await for`,
    // which pauses the subscription); when the tool frame lands, wait 100 ms —
    // the real phone's round trip — then POST the result from the device-tool
    // client, exactly as DeviceToolDispatcher._postResult does. The old code
    // removed the completer in awaitResult, so this POST found nothing and the
    // turn waited out the full 2 s timeout with `timed_out`.
    final llm = _ScriptedLlm(['屏幕上正在显示微信聊天列表。']);
    final server = await shelf_io.serve(
      Api(db, llm: llm, deviceToolTimeout: const Duration(seconds: 2)).handler,
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    final uri = Uri(scheme: 'http', host: '127.0.0.1', port: server.port);

    final client = HttpClient();
    addTearDown(client.close);
    final req = await client.postUrl(uri.resolve('v2/messages'));
    req.headers.set('content-type', 'application/json');
    req.add(
      utf8.encode(
        jsonEncode({
          'text': '读一下屏幕',
          'device_tools': ['read_screen'],
        }),
      ),
    );
    final res = await req.close();
    expect(res.statusCode, 200);

    final stopwatch = Stopwatch()..start();
    final frames = <String>[];
    final done = Completer<void>();
    final subscription = res.transform(utf8.decoder).transform(const LineSplitter()).listen((line) async {
      if (line.isEmpty) return;
      frames.add(line);
      if (line.startsWith('tool: ')) {
        final payload = jsonDecode(utf8.decode(base64Decode(line.substring('tool: '.length)))) as Map<String, dynamic>;
        // The real phone answers in ~100 ms; the stream is still being
        // actively listened while we wait, so the POST must land on a live
        // subscription.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        final postClient = HttpClient();
        final postReq = await postClient.postUrl(uri.resolve('v2/messages/device-tool/${payload['call_id']}/result'));
        postReq.headers.set('content-type', 'application/json');
        postReq.add(
          utf8.encode(
            jsonEncode({
              'result': {
                'ok': true,
                'screen': {
                  'package': 'com.tencent.mm',
                  'nodes': [
                    {'text': '微信'},
                  ],
                },
              },
            }),
          ),
        );
        final postRes = await postReq.close();
        await postRes.drain<void>();
        postClient.close();
      }
    }, onDone: done.complete);
    await done.future.timeout(const Duration(seconds: 8), onTimeout: () => subscription.cancel());
    stopwatch.stop();

    expect(frames.any((f) => f.startsWith('data: ')), isTrue, reason: 'the model answered');
    expect(
      stopwatch.elapsed,
      lessThan(const Duration(seconds: 2)),
      reason: 'a POSTed result must be delivered before the 2 s tool timeout',
    );
    final text = frames.where((f) => f.startsWith('data: ')).join('\n');
    expect(text, isNot(contains('timed_out')), reason: 'the turn did not fail to timed_out');
  });

  test('socket: a screen question that never receives a POST times out under the timeout', () async {
    final llm = _ScriptedLlm(['屏幕读不到，请先开启读屏。']);
    final server = await shelf_io.serve(
      Api(db, llm: llm, deviceToolTimeout: const Duration(milliseconds: 50)).handler,
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    final uri = Uri(scheme: 'http', host: '127.0.0.1', port: server.port);

    final client = HttpClient();
    addTearDown(client.close);
    final req = await client.postUrl(uri.resolve('v2/messages'));
    req.headers.set('content-type', 'application/json');
    req.add(
      utf8.encode(
        jsonEncode({
          'text': '读一下屏幕',
          'device_tools': ['read_screen'],
        }),
      ),
    );
    final res = await req.close();
    expect(res.statusCode, 200);
    final text = await res.transform(utf8.decoder).join();
    expect(text, contains('data: '));
  });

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
    final llm = _ScriptedLlm(['{"tool":"read_screen","arguments":{}}', '屏幕上是微信聊天列表，3 个未读。']);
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

  test('(b) a slow round emits keep-alive comments, fast reply ends at once (D-B13-3)', () async {
    // A read_screen round is big and slow: the non-streamed draft can take >60 s
    // while the client's inactivity timer (streamInactivityTimeout = 60 s) is
    // armed. With a 50 ms interval and a model that answers at 300 ms, comment
    // frames (`: keep-alive`) must appear before the `data:` frame, proving the
    // client never sees 60 quiet seconds. The 300 ms/50 ms ratio is the ~60 s /
    // 20 s production ratio scaled down.
    final llm = _SlowLlm(['屏幕上是浏览器，地址栏在顶部。'], const Duration(milliseconds: 300));
    final handler = boot(llm, chatKeepAlive: const Duration(milliseconds: 50));
    final res = await handler(
      post('/v2/messages', {
        'text': '帮我看看屏幕上',
        'device_tools': ['read_screen'],
      }),
    );
    expect(res.statusCode, 200);
    final frames = <String>[];
    await for (final line in res.read().cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) continue;
      frames.add(line);
      if (line.startsWith('tool: ')) {
        // The screen question emits a read_screen frame first; answer it so the
        // slow model round then runs.
        final payload = jsonDecode(utf8.decode(base64Decode(line.substring('tool: '.length)))) as Map<String, dynamic>;
        await handler(
          post('/v2/messages/device-tool/${payload['call_id']}/result', {
            'result': {'ok': true, 'content': '地址栏在顶部，无未读。'},
          }),
        );
      }
    }
    final dataAt = frames.indexWhere((f) => f.startsWith('data: '));
    final keepAlives = frames.where((f) => f.startsWith(':') && f.contains('keep-alive')).length;
    expect(keepAlives, greaterThan(0), reason: 'a slow round emits at least one keep-alive comment');
    final firstKeepAlive = frames.indexWhere((f) => f.startsWith(':') && f.contains('keep-alive'));
    expect(firstKeepAlive, greaterThan(-1));
    expect(firstKeepAlive, lessThan(dataAt), reason: 'the comment frame precedes the reply data frame');
  });

  test('(a) a fast round ends under a second with no keep-alive (D-B13-3)', () async {
    // A non-screen question with device_tools declared still runs the tool
    // (complete) round. With a 20 s interval and a model that answers in ~0 ms,
    // the whole round must finish immediately (no waiting for the next 20 s
    // tick), so no `: keep-alive` line is emitted.
    final llm = _ScriptedLlm(['今天适合午休。']);
    final handler = boot(llm, chatKeepAlive: const Duration(seconds: 20));
    final stopwatch = Stopwatch()..start();
    final res = await handler(
      post('/v2/messages', {
        'text': '今天天气怎么样',
        'device_tools': ['read_screen'],
      }),
    );
    final text = await res.readAsString();
    stopwatch.stop();
    expect(
      stopwatch.elapsed,
      lessThan(const Duration(seconds: 1)),
      reason: 'a fast round must not wait for the 20 s keep-alive tick',
    );
    expect(text, contains('data: '));
    expect(text, isNot(contains('keep-alive')), reason: 'a fast round emits no keep-alive comment');
  });

  test('(c) a failing tool round surfaces the LlmException error frame with no unhandled error', () async {
    // A non-screen question that hits a failing model throws immediately: the
    // error must be relayed to the caller's catch (an `error:` SSE frame), with
    // no unhandled Future error reported to the test zone.
    final llm = _FailingLlm();
    final handler = boot(llm, chatKeepAlive: const Duration(milliseconds: 20));
    final res = await handler(
      post('/v2/messages', {
        'text': '今天天气怎么样',
        'device_tools': ['read_screen'],
      }),
    );
    final text = await res.readAsString();
    expect(text, contains('error: '));
    expect(text, isNot(contains('keep-alive')));
  });

  test('v2/messages without device_tools still runs one server-side round', () async {
    // The chat path always offers server-side agent tools (conversation/memory
    // search), so the plain single-round path is gone; but a natural-language
    // answer still yields no client `tool:` frame and uses one LLM call.
    final llm = _ScriptedLlm(['你好，我是小蜗。']);
    final handler = boot(llm);
    final res = await handler(post('/v2/messages', {'text': '你好'}));
    expect(res.statusCode, 200);
    final text = await res.readAsString();
    expect(text, contains('data: '));
    expect(text, contains('done: '));
    expect(text, isNot(contains('tool: ')));
    expect(llm.calls, hasLength(1));
    expect(llm.calls.single.first['content'], contains('设备工具'));
  });

  test('v2/messages runs the server-side search_conversations tool (no device tool)', () async {
    // D-B7b-2: "did I mention X" must reach the semantic index server-side even
    // when the client declares no device tools. Seed an untitled conversation,
    // then make the model call search_conversations; assert the result is fed
    // back and the model answers from it.
    final llm = _ScriptedLlm([
      '{"tool":"search_conversations","arguments":{"query":"看牙医"}}',
      '是的，你在 2026-12-10 说过看牙医的事。',
    ]);
    final handler = boot(llm);
    final seeded = await handler(
      Request(
        'POST',
        Uri.parse('http://localhost/v1/conversations/from-segments'),
        body: jsonEncode({
          'client_session_id': 'untitled-chat',
          'transcript_segments': [
            {'text': '我之前说过看牙医的事', 'is_user': false, 'start': 0, 'end': 2},
          ],
        }),
        headers: {'content-type': 'application/json'},
      ),
    );
    expect(seeded.statusCode, 200, reason: await seeded.readAsString());

    final res = await handler(post('/v2/messages', {'text': '我说过看牙医吗'}));
    final text = await res.readAsString();
    expect(text, contains('data: '));
    expect(text, contains('看牙医'));
    // The tool result was fed back to the model as a user turn: an untitled
    // conversation is listed by its start instant, not the "not found" message.
    expect(llm.calls, hasLength(2));
    expect(llm.calls[1].last['role'], 'user');
    final fedBack = llm.calls[1].last['content']!;
    expect(fedBack, contains('工具 search_conversations 返回'));
    expect(fedBack, isNot(contains('没有找到相关对话')));
  });

  test('v2/messages: flat-arg search_conversations carries the transcript text (D-B7c-5)', () async {
    // The real phone model emits flat arguments (query next to tool). With the
    // nested-only parse the query became {} and the tool returned nothing; the
    // model cannot point at an untitled conversation from a bare title/start.
    // After the fix the tool result carries the matched transcript line, so the
    // final answer can name what was found.
    final llm = _ScriptedLlm([
      '{"tool": "search_conversations", "query": "看牙医", "limit": 5}',
      '你在 2026-12-10 说过看牙医的事。',
    ]);
    final handler = boot(llm);
    final seeded = await handler(
      Request(
        'POST',
        Uri.parse('http://localhost/v1/conversations/from-segments'),
        body: jsonEncode({
          'client_session_id': 'flat-arg-chat',
          'transcript_segments': [
            {'text': '我之前说过看牙医的事', 'is_user': false, 'start': 0, 'end': 2},
          ],
        }),
        headers: {'content-type': 'application/json'},
      ),
    );
    expect(seeded.statusCode, 200, reason: await seeded.readAsString());

    final res = await handler(post('/v2/messages', {'text': '我说过看牙医吗'}));
    final text = await res.readAsString();
    expect(text, contains('说过看牙医的事'), reason: 'the final answer is present');
    expect(llm.calls, hasLength(2));
    final fedBack = llm.calls[1].last['content']!;
    expect(fedBack, isNot(contains('没有找到相关对话')), reason: 'the flat query reached the index');
    expect(fedBack, contains('我之前说过看牙医的事'), reason: 'the transcript line is fed back to the model');
  });

  test('v2/messages pre-fetches conversations for a recall question (D-B11-1)', () async {
    // B10/B11: a weak on-device model answered "没提到过" without calling the
    // search tool at all, so the transcript never reached it. Now a recall-style
    // question pre-runs the search and injects the hits into the system prompt,
    // so the answer no longer depends on the model choosing to call the tool.
    // This scripted model answers in natural language and never emits a tool
    // call — yet its system prompt must already carry the matched transcript.
    final llm = _ScriptedLlm(['你在之前的对话里提过看牙医的事。']);
    final handler = boot(llm);
    await handler(
      Request(
        'POST',
        Uri.parse('http://localhost/v1/conversations/from-segments'),
        body: jsonEncode({
          'client_session_id': 'recall-chat',
          'transcript_segments': [
            {'text': '我之前说过看牙医的事', 'is_user': false, 'start': 0, 'end': 2},
          ],
        }),
        headers: {'content-type': 'application/json'},
      ),
    );

    final res = await handler(post('/v2/messages', {'text': '我说过看牙医吗'}));
    await res.readAsString();
    expect(llm.calls, hasLength(1), reason: 'answered in one round, no tool call');
    final system = llm.calls.single.first['content']!;
    expect(system, contains('可能相关的历史对话片段'), reason: 'recall context injected');
    expect(system, contains('看牙医'), reason: 'the matched transcript line is in context');
  });

  test('an ordinary question is not treated as recall', () async {
    final llm = _ScriptedLlm(['你好，我是小蜗。']);
    final handler = boot(llm);
    final res = await handler(post('/v2/messages', {'text': '今天天气怎么样'}));
    await res.readAsString();
    expect(llm.calls.single.first['content'], isNot(contains('可能相关的历史对话片段')));
  });

  test('a real 400-node Chinese screen snapshot is capped to 6000 UTF-8 bytes (D-B14-3)', () async {
    // The phone's XwAccessibilityService returns `{ok, screen:{package, nodes,
    // truncated?}}`, each node with ~18 fields (id, className, text,
    // contentDescription, tooltip, error, paneTitle, viewIdResourceName,
    // password, clickable, scrollable, editable, checkable, checked, selected,
    // enabled, bounds [4], actionIds []), up to 400 nodes. The old cap only
    // trimmed long strings inside Maps (never into the `nodes` List) and
    // compared character counts, so a real snapshot went through untouched and
    // the model saw tens of KB — the round timed out and the answer said the
    // screen could not be read. Cap by UTF-8 bytes over a flattened text-only
    // tree instead.
    final llm = _ScriptedLlm(['屏幕上有很多聊天记录。']);
    final handler = boot(llm);

    Map<String, dynamic> node(int i) => {
      'id': i,
      'className': 'android.widget.TextView',
      'text': '这是第 $i 个节点的中文标签内容',
      'contentDescription': '描述 $i',
      'tooltip': '',
      'error': '',
      'paneTitle': i.isEven ? '标题栏 $i' : '',
      'viewIdResourceName': 'com.example.app:id/text_$i',
      'password': false,
      'clickable': i % 3 == 0,
      'scrollable': false,
      'editable': false,
      'checkable': false,
      'checked': false,
      'selected': false,
      'enabled': true,
      'bounds': [0, i, 100, i + 50],
      'actionIds': i % 5 == 0 ? ['click'] : <String>[],
    };
    // Keep 400 nodes with nested children near the head so the flatten walk
    // runs before the cap drops the tail. The marker exists only in the tool
    // result (never in the question or scripted reply), and the fake LLM must
    // receive it in its prompt for this test to pass.
    final nested = <Map<String, dynamic>>[
      {
        ...node(0),
        'children': [
          node(1),
          {...node(2), 'contentDescription': '蓝色雨伞'},
          node(3),
        ],
      },
      for (var i = 4; i < 400; i++) node(i),
    ];

    final raw = {
      'ok': true,
      'screen': {'package': 'com.example.app', 'nodes': nested, 'truncated': false},
    };
    expect(utf8.encode(jsonEncode(raw)).length, greaterThan(6000), reason: 'the raw snapshot is over the cap');

    final logged = <String>[];
    await runZoned(() async {
      final res = await handler(
        post('/v2/messages?chat_session_id=cap', {
          'text': '帮我看看屏幕上',
          'device_tools': ['read_screen'],
        }),
      );
      expect(res.statusCode, 200);
      await for (final line in res.read().cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter())) {
        if (line.startsWith('tool: ')) {
          final payload =
              jsonDecode(utf8.decode(base64Decode(line.substring('tool: '.length)))) as Map<String, dynamic>;
          final r = await handler(post('/v2/messages/device-tool/${payload['call_id']}/result', {'result': raw}));
          expect(r.statusCode, 200);
        }
      }
    }, zoneSpecification: ZoneSpecification(print: (_, _, _, line) => logged.add(line)));

    // The prompt the model was asked with carries the capped tree, not the raw
    // one: its UTF-8 size is bounded, it kept the first node's Chinese text and
    // a nested child's marker, and the tail was truncated.
    final prompt = llm.calls.single.map((m) => m['content']).join('\n');
    expect(prompt, contains('这是第 0 个节点的中文标签内容'));
    expect(prompt, contains('蓝色雨伞'), reason: 'the nested child marker reached the fake LLM');
    expect(prompt, contains('"truncated":true'));
    final cappedJson = RegExp(r'工具 read_screen 返回: (\{.*?\})\n', dotAll: true).firstMatch(prompt)?.group(1);
    expect(cappedJson, isNotNull, reason: 'the snapshot is embedded in the prompt');
    expect(utf8.encode(cappedJson!).length, lessThanOrEqualTo(6000));
    expect(cappedJson, contains('蓝色雨伞'), reason: 'the nested child survived the cap');
    expect(cappedJson, isNot(contains('这是第 399 个节点的中文标签内容')), reason: 'the tail was truncated');
    // The dropped shape fields (bounds, actionIds, view ids) no longer bloat it.
    expect(cappedJson, isNot(contains('bounds')));
    expect(cappedJson, isNot(contains('actionIds')));

    // Diagnostic logs never carry the marker or other screen content.
    final logText = logged.join('\n');
    expect(
      logged.any((l) => l.startsWith('[device-tool] ')),
      isTrue,
      reason: 'the device-tool log was captured: $logged',
    );
    expect(logged.any((l) => l.startsWith('[chat-turn] ')), isTrue, reason: 'the chat-turn log was captured: $logged');
    expect(logText, isNot(contains('蓝色雨伞')));
    expect(logText, isNot(contains('这是第 0 个节点的中文标签内容')));
  });

  test('a question that asks about the screen reads it up front (M9 read-screen)', () async {
    // M9 §5 (owner 2026-12-12): an explicit "屏幕上有什么"/"读一下屏幕" question
    // deterministically reads the screen before the model answers — the first
    // frame is the read_screen tool call, not the model's reply. This is what
    // B10/B11/B12 never saw (the model chose not to call the tool and answered
    // off-topic). A screenshot is read only into this one answer.
    final llm = _ScriptedLlm(['屏幕上正在显示聊天列表。']);
    final handler = boot(llm);
    final res = await handler(
      post('/v2/messages?chat_session_id=scr', {
        'text': '帮我看看屏幕上有什么内容',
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
        final callId = toolFrame['call_id'] as String;
        final r = await handler(
          post('/v2/messages/device-tool/$callId/result', {
            'result': {
              'ok': true,
              'tree': {
                'root': {'text': '一个叫“微信”的应用，里面有 3 个群聊未读'},
              },
            },
          }),
        );
        expect(r.statusCode, 200, reason: await r.readAsString());
      }
    }

    final prefixes = [for (final f in frames) f.substring(0, f.indexOf(': '))];
    expect(prefixes.first, 'tool', reason: 'a screen question emits the read_screen frame first');
    expect(toolFrame['tool'], 'read_screen');
    expect(llm.calls, hasLength(1), reason: 'the model answered after one screen read round');

    final prompt = llm.calls.single.map((m) => m['content']).join('\n');
    expect(prompt, contains('工具 read_screen 返回'));
    expect(prompt, contains('3 个群聊未读'), reason: 'the captured text reached the model');
    expect(prompt, contains('用户问的是当前屏幕上的内容'));
  });

  test('a screen question without a declared read_screen tool reads nothing (M9 read-screen)', () async {
    final llm = _ScriptedLlm(['我这边看不到你的屏幕，请先在系统设置里开启读屏服务。']);
    final handler = boot(llm);
    final res = await handler(post('/v2/messages', {'text': '读一下屏幕'}));
    final text = await res.readAsString();
    expect(text, isNot(contains('tool: ')), reason: 'no client-declared tool, no tool frame');
    expect(llm.calls, hasLength(1));
    expect(text, contains('done: '));
  });

  test('an ordinary question is not a screen question (M9 read-screen)', () async {
    final llm = _ScriptedLlm(['今天适合午休。']);
    final handler = boot(llm);
    final res = await handler(
      post('/v2/messages', {
        'text': '今天天气怎么样',
        'device_tools': ['read_screen'],
      }),
    );
    final text = await res.readAsString();
    expect(text, isNot(contains('tool: ')), reason: 'ordinary questions do not read the screen');
    expect(llm.calls, hasLength(1));
  });

  test('a "昨天开会有什么内容" question does not read the screen (D-B13-3)', () async {
    // Removing the overly-broad phrase「有什么内容」means a question that merely
    // mentions content (e.g. last meeting) is not a screen read.
    final llm = _ScriptedLlm(['昨天开会说了三件事。']);
    final handler = boot(llm);
    final res = await handler(
      post('/v2/messages', {
        'text': '昨天开会有什么内容',
        'device_tools': ['read_screen'],
      }),
    );
    final text = await res.readAsString();
    expect(text, isNot(contains('tool: ')), reason: '「有什么内容」alone must not read the screen');
    expect(llm.calls, hasLength(1));
  });

  test('a disabled screen read reaches the model so it routes the user (M9 read-screen)', () async {
    final llm = _ScriptedLlm(['请到系统设置里开启读屏服务，然后我再帮你读取屏幕。']);
    final handler = boot(llm);
    final res = await handler(
      post('/v2/messages?chat_session_id=scr2', {
        'text': '读一下屏幕',
        'device_tools': ['read_screen', 'open_accessibility_settings'],
      }),
    );
    await for (final line in res.read().cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter())) {
      if (line.isEmpty) continue;
      if (line.startsWith('tool: ')) {
        final payload = jsonDecode(utf8.decode(base64Decode(line.substring('tool: '.length)))) as Map<String, dynamic>;
        final r = await handler(
          post('/v2/messages/device-tool/${payload['call_id']}/result', {
            'result': {'ok': false, 'reason': 'accessibility_disabled', 'next_tool': 'open_accessibility_settings'},
          }),
        );
        expect(r.statusCode, 200);
      }
    }
    final prompt = llm.calls.single.map((m) => m['content']).join('\n');
    expect(prompt, contains('accessibility_disabled'));
    expect(prompt, contains('open_accessibility_settings'));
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

    test('flat arguments at the top level are read (real on-device shape, D-B7c-5)', () {
      // B7c evidence: the phone's model emitted the args flat next to `tool`,
      // e.g. `{"tool": "search_conversations", "query": "看牙医", "limit": 5}`.
      // The old parser only read `arguments`, dropping the query to {} so the
      // tool searched for nothing and the answer was "没完全理解".
      expect(parseToolCall('{"tool": "search_conversations", "query": "看牙医", "limit": 5}'), {
        'tool': 'search_conversations',
        'arguments': {'query': '看牙医', 'limit': 5},
      });
    });

    test('bad JSON, a non-string tool, or plain prose is not a call', () {
      expect(parseToolCall('{broken'), isNull);
      expect(parseToolCall('{"tool": 1}'), isNull);
      expect(parseToolCall('{"arguments":{}}'), isNull);
      expect(parseToolCall('你好，我是小蜗。'), isNull);
    });
  });

  test('[llm-call] lands on logcat once per provider call (丁)', () async {
    // Spin a fake OpenAI-compatible endpoint; LlmClient.complete prints a
    // `[llm-call]` line (D-B13-3). Dart's `print` is zone-aware, so a
    // ZoneSpecification captures it.
    final fake = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => fake.close(force: true));
    fake.listen((req) async {
      await req.drain<void>();
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({
            'choices': [
              {
                'message': {'content': '甲 乙。'},
              },
            ],
          }),
        );
      await req.response.close();
    });

    final client = LlmClient(upstream: 'http://127.0.0.1:${fake.port}/v1', defaultModel: 'fake');
    final logged = <String>[];
    await runZoned(() async {
      final reply = await client.complete(const []);
      expect(reply.content, '甲 乙。');
    }, zoneSpecification: ZoneSpecification(print: (_, _, _, line) => logged.add(line)));
    client.close();
    expect(
      logged.where((l) => l.startsWith('[llm-call] ')),
      hasLength(1),
      reason: 'exactly one [llm-call] line per provider call; got: $logged',
    );
    expect(logged.single, contains('result=ok'));
  });

  test('[chat-turn] lands on logcat per turn (丁)', () async {
    // A plain question runs one round; the router prints `[chat-turn]` lines
    // (received, end) with the conversation id and turn number, no message text.
    final llm = _ScriptedLlm(['你好，我是小蜗。']);
    final handler = boot(llm);
    final logged = <String>[];
    await runZoned(() async {
      final res = await handler(post('/v2/messages?chat_session_id=ct1', {'text': '你好'}));
      await res.readAsString();
    }, zoneSpecification: ZoneSpecification(print: (_, _, _, line) => logged.add(line)));
    final turns = logged.where((l) => l.startsWith('[chat-turn] ')).toList();
    expect(turns, isNotEmpty, reason: 'a chat turn logs at least one [chat-turn] line; got: $logged');
    expect(turns.any((l) => l.contains('conv=ct1')), isTrue);
    expect(turns.any((l) => l.contains('end=ok')), isTrue);
    expect(turns.any((l) => l.contains('你好')), isFalse, reason: 'no message text in the log');
  });
}
