import 'dart:async';
import 'dart:convert';

/// One tool the client declared it can execute this turn.
///
/// Descriptions and argument schemas mirror the mobile surface
/// (`app/lib/services/device_tools/device_tool_surface.dart`) so one
/// model-facing contract covers both platforms. This local copy is the
/// catalog the backend filters the client's `device_tools` list against.
class DeviceToolSpec {
  const DeviceToolSpec({required this.name, required this.description, required this.inputSchema});

  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;
}

const List<DeviceToolSpec> deviceToolCatalog = [
  DeviceToolSpec(
    name: 'search_contacts',
    description:
        "Resolve a person's name to their phone numbers and email addresses from the local Contacts store. "
        "Use before propose_message when the user names a person instead of giving a handle.",
    inputSchema: {
      'type': 'object',
      'properties': {
        'query': {'type': 'string', 'description': 'Name or partial name to search for.'},
        'limit': {'type': 'number', 'description': 'Maximum contacts to return (default 10, max 50).'},
      },
      'required': ['query'],
    },
  ),
  DeviceToolSpec(
    name: 'propose_message',
    description:
        'Open the system message composer prefilled with a recipient and body. iOS requires the user to tap Send; '
        'the result reports whether they sent or cancelled. This does not send on its own.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'to': {
          'type': 'array',
          'items': {'type': 'string'},
          'description': 'Recipient phone numbers or emails.',
        },
        'text': {'type': 'string', 'description': 'Exact message body to prefill.'},
        'subject': {'type': 'string', 'description': 'Optional subject, when the device supports it.'},
      },
      'required': ['to', 'text'],
    },
  ),
  DeviceToolSpec(
    name: 'request_permission',
    description:
        'Ask the user for a device permission this turn needs. Call only when a tool result says '
        'next_tool=request_permission, and pass the type it named. On iOS the only supported type is contacts.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'type': {'type': 'string', 'description': 'Which permission to ask for (iOS: contacts).'},
      },
      'required': ['type'],
    },
  ),
  // Android screen reading. Names, arguments and the `accessibility_disabled`
  // → `open_accessibility_settings` hand-off mirror
  // `app/lib/services/device_tools/device_tool_surface.dart`; this catalog is
  // only what the backend offers the model, the app answers the `tool:` frame.
  // Before 2026-12-10 the catalog held neither, so `_sendChatMessage` dropped
  // the names the Android client declared and `read_screen` never reached the
  // model at all (real-device defect D-B6-2).
  DeviceToolSpec(
    name: 'read_screen',
    description:
        "Read the current screen's visible text and interactive elements as a structured tree. "
        'Use when the user asks about what is on the screen or about another app.',
    inputSchema: {
      'type': 'object',
      'properties': {
        'maxNodes': {'type': 'number', 'description': 'Maximum nodes to return (default 400).'},
      },
      'required': <String>[],
    },
  ),
  DeviceToolSpec(
    name: 'open_accessibility_settings',
    description: 'Open the system accessibility settings so the user can enable the XiaoWo screen-reading service.',
    inputSchema: {'type': 'object', 'properties': <String, dynamic>{}, 'required': <String>[]},
  ),
];

/// The in-flight device tool calls of one backend. Call ids are registered
/// before their SSE `tool:` frame goes out, so a client that answers before
/// the server starts awaiting still lands; a timed-out or late id is a no-op.
class PendingDeviceTools {
  final _pending = <String, _PendingCall>{};

  Completer<Map<String, dynamic>> register(String callId) {
    final existing = _pending[callId];
    if (existing != null) return existing.completer;
    final entry = _PendingCall(DateTime.now());
    _pending[callId] = entry;
    return entry.completer;
  }

  /// When [callId] was registered, or null when it is not (currently) pending.
  DateTime? registeredAt(String callId) => _pending[callId]?.registeredAt;

  /// Milliseconds since [callId] was registered, or null when not pending.
  int? ageMs(String callId, DateTime now) {
    final at = _pending[callId]?.registeredAt;
    return at == null ? null : now.difference(at).inMilliseconds;
  }

  /// Waits for the result POSTed for [callId]. Throws [TimeoutException]
  /// past [timeout]; the entry is consumed either way, so a late POST for a
  /// timed-out or stale id is ignored (idempotent).
  ///
  /// The entry is NOT removed up front: a device tool's result POST lands
  /// ~0.1 s after the tool frame reaches the client, while the SSE stream is
  /// still parked on the await — removing the completer first meant [complete]
  /// could not find it, so every round waited out the full timeout and returned
  /// `timed_out` even though the phone had already answered (D-B14-3). We take
  /// the completer for the await but leave it registered until the wait ends,
  /// so a POST that lands during the wait still completes it.
  Future<Map<String, dynamic>> awaitResult(String callId, Duration timeout) async {
    final completer = _pending[callId]?.completer;
    if (completer == null) throw TimeoutException('device tool call $callId is not pending');
    try {
      return await completer.future.timeout(timeout);
    } finally {
      _pending.remove(callId);
    }
  }

  /// Completes the pending [callId] with [result]. Returns true when there was
  /// a pending waiter to hand it to; false when the id is not pending or was
  /// already consumed — the POST is then silently a no-op (late).
  bool complete(String callId, Map<String, dynamic> result) {
    final completer = _pending[callId]?.completer;
    if (completer == null || completer.isCompleted) return false;
    completer.complete(result);
    return true;
  }

  /// Resolves the still-outstanding calls in [callIds] — the ones one SSE
  /// stream registered — with a failure, so a closed or cancelled stream
  /// leaves nothing dangling. Other streams' calls are untouched.
  void failAll(Iterable<String> callIds, [String reason = 'stream_closed']) {
    for (final callId in callIds) {
      final entry = _pending.remove(callId);
      final completer = entry?.completer;
      if (completer != null && !completer.isCompleted) {
        completer.complete({'ok': false, 'reason': reason});
      }
    }
  }
}

class _PendingCall {
  _PendingCall(this.registeredAt);

  final DateTime registeredAt;
  final Completer<Map<String, dynamic>> completer = Completer<Map<String, dynamic>>();
}

/// Prompt-level tool protocol for models without native tool-calling (the
/// on-device surface only has `stream`/`complete`). The model either answers
/// in natural language or emits exactly one JSON object naming a tool; the
/// chat loop parses it, runs the tool on the client, and feeds the result
/// back as the next user message.
String toolProtocolPrompt(List<DeviceToolSpec> tools) {
  final entries = tools
      .map((t) {
        final args = (t.inputSchema['properties'] as Map?) ?? const {};
        final params = args.entries.map((e) => '${e.key}(${(e.value as Map)['type'] ?? 'any'})').join(', ');
        return '- ${t.name}($params): ${t.description}';
      })
      .join('\n');
  return [
    '',
    '## 设备工具',
    '本次对话中，设备上有以下工具可供调用：',
    entries,
    '当且仅当你需要使用工具时，只输出一行严格的 JSON（不要输出任何其他文字）：',
    '{"tool": "工具名", "arguments": {参数对象}}',
    '系统会执行该工具并把结果作为新的用户消息发回，你再继续。',
    '如果不需要任何工具，直接用自然语言回答，不要以 { 开头。',
    '',
  ].join('\n');
}

/// Extracts the model's JSON tool call from [text]: the first balanced
/// `{...}` block that decodes into a map with a string `tool`. Null when the
/// model answered in natural language (or emitted unusable JSON) — the
/// caller treats that text as the final answer.
///
/// The prompt asks for the nested `{"tool": ..., "arguments": {...}}` shape,
/// but real on-device models also emit FLAT arguments at the top level
/// (`{"tool": "search_conversations", "query": "看牙医", "limit": 5}`). B7c
/// evidence (D-B7c-5) shows exactly that: the nested-only parse dropped the
/// query to `{}`, the tool searched for nothing, and the assistant answered
/// "没完全理解". Accept flat args when `arguments` is absent or not a Map.
Map<String, dynamic>? parseToolCall(String text) {
  final block = _firstBalancedObject(text);
  if (block == null) return null;
  final dynamic decoded;
  try {
    decoded = jsonDecode(block);
  } catch (_) {
    return null;
  }
  if (decoded is! Map || decoded['tool'] is! String) return null;
  final tool = decoded['tool'] as String;
  final args = decoded['arguments'];
  if (args is Map) {
    return {'tool': tool, 'arguments': Map<String, dynamic>.from(args)};
  }
  // Flat shape: every top-level entry except `tool`/`arguments` is an argument.
  final flat = <String, dynamic>{};
  for (final entry in decoded.entries) {
    if (entry.key == 'tool' || entry.key == 'arguments') continue;
    flat['${entry.key}'] = entry.value;
  }
  return {'tool': tool, 'arguments': flat};
}

/// First `{...}` whose braces balance, ignoring braces inside JSON strings.
String? _firstBalancedObject(String text) {
  final start = text.indexOf('{');
  if (start < 0) return null;
  var depth = 0;
  var inString = false;
  var escaped = false;
  for (var i = start; i < text.length; i++) {
    final ch = text[i];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (ch == r'\') {
        escaped = true;
      } else if (ch == '"') {
        inString = false;
      }
      continue;
    }
    if (ch == '"') {
      inString = true;
    } else if (ch == '{') {
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth == 0) return text.substring(start, i + 1);
    }
  }
  return null;
}

/// True when [text] reads like the user asking about something said in an
/// earlier conversation ("did I mention…", "我之前说过…吗", "那天说的…").
///
/// The chat path pre-runs the conversation search on such a question and feeds
/// the hits into the model's context, so a "总管搜索" answer always consults the
/// transcript first instead of relying on the model choosing to call the tool —
/// B10/B11 showed a weak on-device model skipping the tool call and answering
/// "没提到过" (D-B11-1). Narrow on purpose: an ordinary question still lets the
/// model answer (and call tools) normally.
bool looksLikeRecallQuestion(String text) {
  final t = text.trim();
  if (t.isEmpty) return false;
  // "Did I (ever) mention / say / talk about …" in Chinese and English.
  const phrases = <String>[
    '之前说',
    '之前提',
    '以前说',
    '以前提',
    '我说过',
    '提过',
    '说过',
    '聊过',
    '那天说',
    '那次说',
    '前几天',
    '昨天说',
    '今天说',
    '有没有说',
    '有没有提',
    '还记不记得',
    '记不记得',
    '记得我',
    '我说的话',
    'did i',
    'have i',
    'did we',
    'remember when',
    'previously',
  ];
  final lower = t.toLowerCase();
  return phrases.any((p) => lower.contains(p));
}

/// True when the user is explicitly asking what is on the screen / to read the
/// screen — the deterministic trigger that pre-runs `read_screen` and hands its
/// snapshot to the model before answering (M9 §5, owner 2026-12-12). Narrow on
/// purpose (mirrors [looksLikeRecallQuestion]): only an explicit ask runs the
/// accessibility snapshot up front; every other question lets the model answer
/// and call tools exactly as before.
bool looksLikeScreenQuestion(String text) {
  final t = text.trim();
  if (t.isEmpty) return false;
  const phrases = <String>[
    '屏幕上有什么',
    '屏幕上是什么',
    '屏幕内容',
    '帮我看看这个页面',
    '帮我看看屏幕上',
    '读一下屏幕',
    '读屏',
    '读一读屏幕',
    '看看屏幕上',
    '看看这个页面',
    '这个页面有什么',
    'what is on the screen',
    'read the screen',
    'what does the screen show',
    'read me the screen',
    'tell me what is on the screen',
  ];
  final lower = t.toLowerCase();
  return phrases.any((p) => lower.contains(p));
}
