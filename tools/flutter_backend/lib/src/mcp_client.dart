import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// One tool an external MCP server advertises (`tools/list`).
class McpTool {
  const McpTool({required this.name, required this.description, required this.inputSchema});

  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;

  Map<String, dynamic> toJson() => {'name': name, 'description': description, 'parameters': inputSchema};

  /// One MCP tool advertises its schema under `inputSchema`; the app's
  /// `chat_tools` wire shape calls it `parameters`. Both spellings decode.
  factory McpTool.fromJson(Map<String, dynamic> json) {
    final schema = json['inputSchema'] ?? json['parameters'];
    return McpTool(
      name: json['name'] as String,
      description: json['description'] as String? ?? '',
      inputSchema: schema is Map
          ? Map<String, dynamic>.from(schema)
          : {'type': 'object', 'properties': <String, Object?>{}},
    );
  }
}

class McpException implements Exception {
  McpException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// MCP client over the Streamable HTTP transport (JSON-RPC 2.0).
///
/// `POST v1/apps/mcp` uses it to register an external MCP server as a local
/// app: [connect] runs `initialize`, [listTools] fills the app's `chat_tools`,
/// and [callTool] proxies a model-chosen call back to the server. Only the
/// request/response half of the transport is used — no SSE upgrade, no OAuth
/// (a 401 surfaces as [HttpException] so the route can say so plainly).
class McpSession {
  McpSession._(this._client, this.url);

  final http.Client _client;
  final Uri url;
  String? _sessionId;
  int _nextId = 1;
  Duration _timeout = const Duration(seconds: 20);
  Map<String, String> _extraHeaders = const {};

  static const _protocolVersion = '2025-06-18';

  /// Opens a session: `initialize` + `notifications/initialized`. Throws
  /// [McpException] with the server's message on any error.
  static Future<McpSession> connect(
    Uri url, {
    http.Client? client,
    Duration timeout = const Duration(seconds: 20),
    Map<String, String> headers = const {},
  }) async {
    final session = McpSession._(client ?? http.Client(), url);
    session._timeout = timeout;
    session._extraHeaders = headers;
    session._initialized = await session._rpc('initialize', {
      'protocolVersion': _protocolVersion,
      'capabilities': <String, Object?>{},
      'clientInfo': {'name': 'xiaowo-local', 'version': '0.1.0'},
    });
    // A notification has no id and no reply body; the server answers 200/202.
    await session._notify('notifications/initialized');
    return session;
  }

  late final Map<String, dynamic> _initialized;
  Map<String, dynamic> get initialized => _initialized;

  Future<List<McpTool>> listTools() async {
    final result = await _rpc('tools/list', <String, Object?>{});
    final tools = (result['tools'] as List?) ?? const [];
    return [
      for (final t in tools)
        if (t is Map) McpTool.fromJson(Map<String, dynamic>.from(t)),
    ];
  }

  /// Runs `tools/call`, returning the concatenated text content blocks.
  Future<String> callTool(String name, Map<String, dynamic> arguments) async {
    final result = await _rpc('tools/call', {'name': name, 'arguments': arguments});
    final content = (result['content'] as List?) ?? const [];
    final text = [
      for (final block in content)
        if (block is Map && block['type'] == 'text') '${block['text'] ?? ''}',
    ].join('\n');
    if (result['isError'] == true) throw McpException(text.isEmpty ? '工具执行失败' : text);
    return text;
  }

  void close() => _client.close();

  Future<Map<String, dynamic>> _rpc(String method, Map<String, dynamic> params) async {
    final id = _nextId++;
    final payload = <String, dynamic>{'jsonrpc': '2.0', 'id': id, 'method': method, 'params': params};
    final body = await _post(payload);
    if (body['error'] is Map) {
      throw McpException('${(body['error'] as Map)['message'] ?? 'MCP 错误'}');
    }
    final result = body['result'];
    return result is Map ? Map<String, dynamic>.from(result) : <String, dynamic>{};
  }

  Future<void> _notify(String method) async {
    await _post({'jsonrpc': '2.0', 'method': method, 'params': <String, Object?>{}});
  }

  Future<Map<String, dynamic>> _post(Map<String, dynamic> payload) async {
    final headers = {
      'content-type': 'application/json',
      'accept': 'application/json, text/event-stream',
      'mcp-session-id': ?_sessionId,
      ..._extraHeaders,
    };
    final http.Response res;
    try {
      res = await _client.post(url, headers: headers, body: jsonEncode(payload)).timeout(_timeout);
    } on TimeoutException {
      throw McpException('MCP 服务器 $url 响应超时');
    } catch (e) {
      throw McpException('无法连接 MCP 服务器 $url：$e');
    }
    final session = res.headers['mcp-session-id'];
    if (session != null && session.isNotEmpty) _sessionId = session;
    if (res.statusCode == 401 || res.statusCode == 403) {
      throw McpException('MCP 服务器要求 OAuth 授权，本地后端暂不支持');
    }
    if (res.statusCode >= 400) {
      throw McpException('MCP 服务器返回 HTTP ${res.statusCode}');
    }
    if (res.body.trim().isEmpty) return const {};
    return _decodeReply(res, payload['id']);
  }

  /// Streamable HTTP servers answer either a bare JSON object or an SSE
  /// stream whose `data:` frames carry the JSON-RPC reply.
  Map<String, dynamic> _decodeReply(http.Response res, Object? id) {
    final type = res.headers['content-type'] ?? '';
    if (!type.contains('text/event-stream')) {
      return _asReply(res.body, id);
    }
    Map<String, dynamic>? match;
    for (final line in const LineSplitter().convert(res.body)) {
      if (!line.startsWith('data:')) continue;
      final data = line.substring(5).trim();
      if (data.isEmpty) continue;
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map && (id == null || decoded['id'] == id)) {
          match = Map<String, dynamic>.from(decoded);
        }
      } catch (_) {
        // Non-JSON event (keep-alive / progress): skip.
      }
    }
    if (match == null) throw McpException('MCP 服务器没有返回 JSON-RPC 响应');
    return match;
  }

  Map<String, dynamic> _asReply(String raw, Object? id) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // fall through to the shape error
    }
    throw McpException('MCP 服务器响应不是 JSON-RPC 对象');
  }
}

/// Connects to an MCP server URL. Injected so tests run without the network.
typedef McpConnector = Future<McpSession> Function(Uri url);
