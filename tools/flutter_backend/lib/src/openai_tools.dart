import 'dart:convert';

import 'package:uuid/uuid.dart';

const _uuid = Uuid();

/// OpenAI tool calling on top of a plain-text LLM surface.
///
/// `LlmSurface` carries no tools parameter, so `/v2/chat/completions`
/// speaks the protocol at the prompt level: the request's tools are
/// rendered into a leading system message ([toolsProtocolPrompt]), the
/// model replies with either natural language or one JSON object, and
/// [parseToolCalls] turns that object back into the OpenAI `tool_calls`
/// wire shape.
///
/// Prompt-side half: describes the OpenAI `tools` array entries
/// (`{type:'function', function:{name, description, parameters}}`) and the
/// reply contract. [toolChoice] is the request's `tool_choice` value —
/// 'auto'/absent is the default instruction, 'none' / 'required' / a
/// named-function map each force one behavior.
String toolsProtocolPrompt(List<dynamic> tools, {Object? toolChoice}) {
  final lines = <String>[
    '你可以调用下列工具。需要调用工具时，只输出一个 JSON 对象（不要输出任何其他文字），格式：',
    '{"tool_calls":[{"id":"<唯一id>","function":{"name":"<函数名>","arguments":"<参数JSON字符串>"}}]}',
    '不需要调用工具时，直接用自然语言回答。可用的工具：',
  ];
  for (final t in tools) {
    final f = t is Map ? t['function'] : null;
    if (f is! Map) continue;
    var spec = '- ${f['name']}';
    final desc = f['description'];
    if (desc is String && desc.isNotEmpty) spec += ': $desc';
    if (f['parameters'] != null) spec += ' 参数: ${jsonEncode(f['parameters'])}';
    lines.add(spec);
  }
  if (toolChoice == 'required') {
    lines.add('必须调用其中一个工具。');
  } else if (toolChoice == 'none') {
    lines.add('不要调用任何工具，直接用自然语言回答。');
  } else if (toolChoice is Map) {
    final fn = toolChoice['function'];
    final name = fn is Map ? fn['name'] : null;
    if (name is String) lines.add('必须调用函数 $name。');
  }
  return lines.join('\n');
}

/// Reply-side half: extracts the `tool_calls` object out of the model text.
/// Returns calls normalized to the OpenAI shape (id, type, function name and
/// string arguments), or null for natural-language replies, an empty
/// `tool_calls` array, or text that does not decode.
List<Map<String, dynamic>>? parseToolCalls(String text) {
  for (final candidate in _balancedJsonObjects(text)) {
    dynamic decoded;
    try {
      decoded = jsonDecode(candidate);
    } catch (_) {
      continue;
    }
    final calls = decoded is Map ? decoded['tool_calls'] : null;
    if (calls is! List || calls.isEmpty) continue;
    final out = <Map<String, dynamic>>[];
    for (final c in calls) {
      final fn = c is Map ? c['function'] : null;
      final name = fn is Map ? fn['name'] : null;
      if (name is! String || name.isEmpty) continue;
      final id = c is Map && c['id'] is String && (c['id'] as String).isNotEmpty
          ? c['id'] as String
          : 'call_${_uuid.v4()}';
      final args = fn['arguments'];
      out.add({
        'id': id,
        'type': 'function',
        'function': {'name': name, 'arguments': args is String ? args : jsonEncode(args ?? {})},
      });
    }
    if (out.isNotEmpty) return out;
  }
  return null;
}

/// Non-streaming response body, shape-compatible with the existing
/// `/v2/chat/completions` reply: a content-only reply renders byte-identical
/// JSON, a tool reply carries `tool_calls` and a null content.
Map<String, dynamic> chatCompletionResponse({
  required String model,
  String? content,
  List<Map<String, dynamic>>? toolCalls,
  required String finishReason,
}) => {
  'id': 'chatcmpl-${_uuid.v4()}',
  'object': 'chat.completion',
  'model': model,
  'choices': [
    {
      'index': 0,
      'message': {'role': 'assistant', 'content': content, 'tool_calls': ?toolCalls},
      'finish_reason': finishReason,
    },
  ],
};

/// Streaming tool_calls delta: every call in one chunk, full arguments, no
/// per-token increments — a local simplification that OpenAI SDK clients
/// accept as the "first chunk carries the whole call" shape.
Map<String, dynamic> toolCallDeltaChunk({required String model, required List<Map<String, dynamic>> calls}) => {
  'id': 'chatcmpl-local',
  'object': 'chat.completion.chunk',
  'model': model,
  'choices': [
    {
      'index': 0,
      'delta': {
        'tool_calls': [
          for (var i = 0; i < calls.length; i++)
            {'index': i, 'id': calls[i]['id'], 'type': 'function', 'function': calls[i]['function']},
        ],
      },
      'finish_reason': null,
    },
  ],
};

/// Balanced top-level `{...}` substrings of [text], ignoring braces inside
/// JSON strings — handles prose noise around the model's JSON object.
Iterable<String> _balancedJsonObjects(String text) sync* {
  var depth = 0;
  var start = -1;
  var inString = false;
  var escaped = false;
  for (var i = 0; i < text.length; i++) {
    final ch = text[i];
    if (escaped) {
      escaped = false;
    } else if (inString) {
      if (ch == '\\') {
        escaped = true;
      } else if (ch == '"') {
        inString = false;
      }
    } else if (ch == '"') {
      inString = true;
    } else if (ch == '{') {
      if (depth == 0) start = i;
      depth++;
    } else if (ch == '}') {
      if (depth > 0 && --depth == 0) yield text.substring(start, i + 1);
    }
  }
}
