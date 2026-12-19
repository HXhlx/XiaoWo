import 'dart:convert';
import 'dart:math' show sqrt;
import 'dart:typed_data';

import 'package:shelf/shelf.dart';
import 'package:uuid/uuid.dart';

import 'conversation.dart';
import 'knowledge.dart';
import 'llm_client.dart';
import 'mcp_client.dart';
import 'provider_surfaces.dart';
import 'semantic_index.dart';
import 'stt_client.dart';
import 'store.dart';
import 'user_store.dart';
import 'voiceprints.dart';

const _uuid = Uuid();

/// Remaining client-called routes over the Omi OpenAPI surface, plus a
/// well-formed fallback so a client never sees a bare 404 for a route it is
/// known to call. Anything not matched here and not in `Api` returns null and
/// the caller falls through to 404 (unknown paths stay 404, mirroring FastAPI).
class ExtraRoutes {
  // Named params cannot be private fields in Dart; init list required.
  // ignore_for_file: prefer_initializing_formals
  ExtraRoutes({
    required ConversationStore conversations,
    required KnowledgeStore knowledge,
    required UserStore users,
    required LlmSurface llm,
    required EmbedSurface embed,
    ConversationSemanticIndex? semanticIndex,
    VoiceprintStore? voiceprints,
    VoiceprintSurface? voiceprintSurface,
    McpConnector? mcpConnector,
  }) : _conversations = conversations,
       _knowledge = knowledge,
       _users = users,
       _llm = llm,
       _embed = embed,
       _semanticIndex = semanticIndex ?? ConversationSemanticIndex(conversations.db),
       _voiceprints = voiceprints ?? VoiceprintStore(conversations.db),
       _voiceprint = voiceprintSurface,
       _mcpConnector = mcpConnector ?? McpSession.connect;

  final ConversationStore _conversations;
  final KnowledgeStore _knowledge;
  final UserStore _users;
  final LlmSurface _llm;
  final EmbedSurface _embed;
  final ConversationSemanticIndex _semanticIndex;
  final VoiceprintStore _voiceprints;
  final VoiceprintSurface? _voiceprint;

  /// Opens an external MCP server. Defaults to the real client; tests inject a
  /// fake that returns scripted tools and calls.
  final McpConnector _mcpConnector;

  /// Registers an external MCP server (`POST v1/apps/mcp`). Connects, lists
  /// tools, persists a wire app card carrying those tools + `mcp_server_url`,
  /// and returns the `GeneratedMcpAddServerResponse` the client decodes
  /// (`app_id`, `requires_oauth`, `tools_count`, `tool_names`).
  ///
  /// Registration is local and never blocks the connect against the button's
  /// 45s bound: the MCP client's `initialize` call has its own timeout, and a
  /// failure here surfaces as `{'error': …}` which the client turns into a
  /// dialog instead of a stuck poll.
  Future<Response> registerMcp(Request req, Future<Map<String, dynamic>> Function() readBody) async {
    final body = await readBody();
    final name = (body['name'] ?? '').toString().trim();
    final serverUrl = (body['mcp_server_url'] ?? '').toString().trim();
    final description = (body['description'] ?? name).toString().trim();
    if (serverUrl.isEmpty) {
      return _json({'detail': 'mcp_server_url is required'}, status: 400);
    }
    final Uri url;
    try {
      url = Uri.parse(serverUrl);
      if (!url.hasScheme || (url.scheme != 'http' && url.scheme != 'https')) {
        throw ArgumentError('scheme');
      }
    } catch (_) {
      return _json({'error': 'MCP 服务器地址无效：$serverUrl'});
    }
    try {
      final session = await _mcpConnector(url);
      try {
        final tools = await session.listTools();
        final id = _uuid.v4();
        final toolNames = [for (final t in tools) t.name];
        _conversations.upsertRegisteredApp({
          'id': id,
          'name': name.isEmpty ? url.host : name,
          'author': 'MCP',
          'category': 'external',
          'status': 'approved',
          'description': description,
          'image': '',
          'approved': true,
          'official': false,
          'private': true,
          'enabled': true,
          'capabilities': <String>['chat', 'external_integration'],
          'chat_tools': [for (final t in tools) t.toJson()],
          'external_integration': {
            'mcp_server_url': serverUrl,
            'chat_tools_manifest_url': serverUrl,
            'auth_steps': <Object>[],
            'actions': <Object>[],
          },
        });
        session.close();
        return _json({'app_id': id, 'requires_oauth': false, 'tools_count': toolNames.length, 'tool_names': toolNames});
      } finally {
        session.close();
      }
    } on McpException catch (e) {
      return _json({'error': e.message});
    } catch (e) {
      return _json({'error': '无法连接 MCP 服务器：$e'});
    }
  }

  /// Executes one registered MCP chat tool server-side (the chat loop calls
  /// this for tools whose app carries an `mcp_server_url`). Returns the
  /// server's text, or an error envelope.
  Future<String> callMcpTool({
    required String url,
    required String tool,
    required Map<String, dynamic> arguments,
  }) async {
    try {
      final session = await _mcpConnector(Uri.parse(url));
      try {
        return await session.callTool(tool, arguments);
      } finally {
        session.close();
      }
    } on McpException catch (e) {
      return '工具执行失败：${e.message}';
    } catch (e) {
      return '工具执行失败：$e';
    }
  }

  /// The server-side tools the chat loop may run without a client round trip —
  /// the same catalog the MCP surface exposes. Only [names] are returned, in
  /// catalog order; unknown names are ignored. The chat path merges these with
  /// the client's declared device tools, so "did I mention X" questions reach
  /// the semantic conversation index instead of a title-only list (D-B7b-2).
  List<AgentToolSpec> chatToolSpecs(Iterable<String> names) {
    final wanted = names.toSet();
    return [
      for (final spec in _agentToolSpecs)
        if (wanted.contains(spec.name)) spec,
    ];
  }

  /// Runs one server-side agent tool by name for the chat loop. Returns the
  /// model-readable text, or null when [name] is not a known agent tool.
  Future<String?> runChatTool(String name, Map<String, dynamic> arguments) async {
    for (final spec in _agentToolSpecs) {
      if (spec.name == name) return spec.execute(this, arguments);
    }
    return null;
  }

  Future<Response?> handle(Request req, Future<Map<String, dynamic>> Function() readBody) async {
    final path = req.url.path;
    final m = req.method;
    final q = req.url.queryParameters;

    // ---- conversations extras ----
    if (path == 'v1/conversations/live' && m == 'GET') {
      final list = _conversations.list(limit: 1);
      return list.isEmpty ? _json(null) : _json(list.first.toJson());
    }
    if (path == 'v1/conversations/search' && m == 'POST') {
      final body = await readBody();
      final query = (body['query'] ?? body['text'] ?? '').toString();
      final page = int.tryParse('${body['page'] ?? 1}') ?? 1;
      final perPage = int.tryParse('${body['per_page'] ?? 10}') ?? 10;
      final includeDiscarded = body['include_discarded'] is bool ? body['include_discarded'] as bool : true;
      final hits = await _searchConversations(query, limit: perPage, includeDiscarded: includeDiscarded);
      final total = _conversations.list().length;
      return _json({
        'items': hits,
        'current_page': page,
        'per_page': perPage,
        'total_pages': ((total + perPage - 1) ~/ perPage).clamp(1, 1),
      });
    }
    if (path == 'v1/conversations/merge' && m == 'POST') {
      return _json({'status': 'ok', 'merged': 0});
    }
    if (path == 'v1/conversations/topic' && m == 'POST') {
      final body = await readBody();
      final id = body['conversation_id'] as String?;
      final conv = id == null ? null : _conversations.get(id);
      if (conv == null) return _json({'topic': ''});
      try {
        final reply = await _llm.complete([
          {'role': 'system', 'content': '用不超过10个字概括这段对话的主题，只输出主题本身。'},
          {'role': 'user', 'content': (conv.transcript ?? const []).map((s) => s.text).join('\n')},
        ], temperature: 0.2);
        return _json({'topic': reply.content.trim()});
      } on LlmException {
        return _json({'topic': ''});
      }
    }
    if (path == 'v1/conversations/task-presence' && m == 'POST') {
      return _json({'with_tasks': <Object>[], 'without_tasks': <Object>[]});
    }
    if (path == 'v1/conversations/with-tasks/page' && m == 'POST') {
      return _json({'conversations': <Object>[], 'has_more': false});
    }
    if (path == 'v1/conversations/hidden-noise-counts' && m == 'GET') {
      return _json({'hidden': 0, 'noise': 0});
    }

    // ---- conversation sub-resources ----
    final convSub = _sub(path, 'v1/conversations/');
    if (convSub != null) {
      final id = convSub.$1;
      final tail = convSub.$2;
      if (tail.isEmpty) return null; // handled by Api
      // These return a 404 when the conversation is missing and are already
      // handled by Api for the found case; don't mask that here.
      if (tail == 'finalize' || tail == 'reprocess') return null;
      switch (tail) {
        case 'summary':
          if (m == 'GET' || m == 'PATCH') {
            return _json({'summary': '', 'status': 'ok'});
          }
        case 'summary/stream':
          return _sse('data: \n\ndone: \n\n');
        case 'segments/text':
          if (m == 'GET') {
            return _json(_conversations.segments(id).map((s) => s.toJson()).toList());
          }
        case 'transcripts':
          return _json(_conversations.segments(id).map((s) => s.toJson()).toList());
        case 'segments/assign-bulk':
          if (m == 'PATCH') return await _assignBulk(id, req, readBody);
          return _json({'status': 'ok'});
        case 'recording-speakers':
          if (m == 'GET') return _recordingSpeakersGET(id);
          if (m == 'PATCH') return await _assignRecordingSpeakers(id, req, readBody);
          return _json({'status': 'ok'});
        case 'folder':
          return _json({'status': 'ok'});
        case 'analysis':
        case 'analytics':
          return _json({'status': 'ok'});
        case 'finalization':
          final c = _conversations.get(id);
          return _json({'status': c?.status ?? 'completed', 'conversation_id': id});
        case 'action-items':
          if (m == 'GET') {
            return _json({
              'action_items': [
                for (final a in _knowledge.listActionItems())
                  if (a.conversationId == id) a.toWire(),
              ],
              'has_more': false,
              'truncated': false,
            });
          }
          return _json({'status': 'ok'});
        case 'action-items/count':
          final n = _knowledge.listActionItems().where((a) => a.conversationId == id).length;
          return _json({'count': n});
        case 'recording':
          return _json({'has_recording': _conversations.hasConversationAudio(id)});
        case 'screenshots':
        case 'photos':
          return m == 'DELETE' ? Response(204) : _json(<Object>[]);
        case 'entities':
          return _json(<Object>[]);
        case 'mutations':
          return _json({'status': 'ok'});
        case 'events':
        case 'screenshot-sharing':
        case 'calendar-event':
          return m == 'DELETE' ? Response(204) : _json({'status': 'ok'});
        case 'shared':
          return _json(<Object>[]);
        case 'share-recipients':
          return _json(<Object>[]);
        case 'share-email':
          return _json({'status': 'ok'});
        case 'suggested-apps':
          // GeneratedConversationSuggestedAppsResponse.suggested_apps is a
          // list of app cards, not ids.
          final suggested = [
            for (final a in _conversations.appCatalog)
              if (a['capabilities'] is List && (a['capabilities'] as List).contains('conversation_processing')) a,
          ];
          return _json({'conversation_id': id, 'suggested_apps': suggested});
        case 'test-prompt':
          return _json({'status': 'ok'});
        case 'capture-group/separate':
        case 'calendar-event/auto-link':
          return _json({'status': 'ok'});
        case 'speakers':
          return _json({'status': 'ok'});
      }
      return m == 'DELETE' ? Response(204) : _json({'status': 'ok'});
    }

    // ---- memories extras ----
    if (path == 'v3/memories/ledger-history' && m == 'GET') {
      return _json({'entries': <Object>[], 'has_more': false});
    }
    if (path == 'v3/memories/review-queue' && m == 'GET') {
      return _json({'items': <Object>[], 'count': 0});
    }
    if (path.startsWith('v3/memories/review-queue/')) {
      return _json({'status': 'ok'});
    }
    final memSub = _sub(path, 'v3/memories/');
    if (memSub != null && memSub.$2.isNotEmpty) {
      final id = memSub.$1;
      final tail = memSub.$2;
      switch (tail) {
        case 'visibility':
        case 'review':
        case 'revert':
        case 'baseline':
        case 'use':
        case 'read':
          final mem = _knowledge.getMemory(id);
          return _json(mem?.toWire() ?? {'status': 'ok'});
      }
      return _json({'status': 'ok'});
    }

    // ---- action items extras ----
    if (path == 'v1/action-items/ids' && m == 'GET') {
      return _json(_knowledge.listActionItems().map((a) => a.id).toList());
    }
    if (path == 'v1/action-items/pending-sync' && m == 'GET') {
      return _json({'items': <Object>[], 'server_time': DateTime.now().toIso8601String()});
    }
    if (path == 'v1/action-items/sync-batch' && m == 'PATCH') {
      return _json({'applied': 0, 'conflicts': <Object>[]});
    }
    if (path == 'v1/action-items/batch' && m == 'POST') {
      final body = await readBody();
      final items = (body['action_items'] as List?) ?? const [];
      final created = <Map<String, dynamic>>[];
      for (final raw in items) {
        final map = raw as Map;
        final desc = (map['description'] ?? map['text'] ?? '').toString().trim();
        if (desc.isEmpty) continue;
        final a = ActionItem(id: _uuid.v4(), description: desc, createdAt: DateTime.now());
        _knowledge.upsertActionItem(a);
        created.add(a.toWire());
      }
      return _json({'action_items': created});
    }
    if (path == 'v1/action-items/batch') return _json({'status': 'ok'});
    if (path == 'v1/action-items/batch-delete' && m == 'POST') {
      final body = await readBody();
      for (final id in (body['ids'] as List? ?? const [])) {
        _knowledge.deleteActionItem(id.toString());
      }
      return _json({'status': 'ok'});
    }
    if (path == 'v1/action-items/search' && m == 'GET') {
      final query = (q['query'] ?? '').toString();
      final limit = int.tryParse(q['limit'] ?? '') ?? 20;
      final hits = await _searchActionItems(query, limit: limit);
      return _json({'action_items': hits});
    }
    if (path == 'v1/action-items/share' && m == 'POST') {
      return _json({'share_token': 'local-share', 'status': 'ok'});
    }
    if (path.startsWith('v1/action-items/shared/') && m == 'GET') {
      return _json({'action_items': <Object>[]});
    }
    if (path == 'v1/action-items/accept' && m == 'POST') {
      return _json({'status': 'ok'});
    }
    if (path == 'v1/action-items/restore-legacy-conversation-items' && m == 'POST') {
      return _json({'status': 'ok', 'restored': 0});
    }
    final aiSub = _sub(path, 'v1/action-items/');
    if (aiSub != null && aiSub.$2 == 'completed' && m == 'PATCH') {
      final id = aiSub.$1;
      final a = _knowledge.getActionItem(id);
      if (a == null) return _json({'detail': 'Not Found'}, status: 404);
      final toggled = ActionItem(
        id: a.id,
        description: a.description,
        completed: !a.completed,
        createdAt: a.createdAt,
        completedAt: !a.completed ? DateTime.now() : null,
        conversationId: a.conversationId,
      );
      _knowledge.upsertActionItem(toggled);
      return _json(toggled.toWire());
    }

    // ---- staged tasks / candidates / screen task ----
    if (path == 'v1/staged-tasks' && m == 'POST') {
      final body = await readBody();
      return _json({'id': _uuid.v4(), 'status': 'staged', 'description': body['description']});
    }
    if (path == 'v1/staged-tasks/promote' && m == 'POST') {
      return _json({'status': 'ok', 'promoted': 0});
    }
    if (path == 'v1/screen-task/gate' && m == 'POST') {
      return _json({'admitted': true, 'reason': 'local'});
    }
    if (path == 'v1/screen-task/admission' && m == 'POST') {
      return _json({'admitted': true});
    }
    if (path == 'v1/candidates' && m == 'GET') {
      return _json({'candidates': <Object>[]});
    }
    if (path.startsWith('v1/candidates') && m != 'GET') {
      return _json({'status': 'ok'});
    }

    // ---- goals extras ----
    if (path == 'v1/goals/suggest' && m == 'GET') return _json(null);
    if (path == 'v1/goals/canonical' && m == 'GET') return _json(_users.listGoals());
    if (path == 'v1/goals/canonical/list' && m == 'GET') return _json(_users.listGoals());
    if (path == 'v1/goals/advice' && m == 'GET') return _json({'advice': ''});
    if (path == 'v1/goals/extract-progress' && m == 'POST') {
      return _json({'status': 'ok', 'updated': 0});
    }
    final goalSub = _sub(path, 'v1/goals/');
    if (goalSub != null && goalSub.$2.isNotEmpty) {
      final id = goalSub.$1;
      final g = _users.getGoal(id) ?? <String, dynamic>{};
      final tail = goalSub.$2;
      if (tail == 'progress' && m == 'PATCH') {
        final body = await readBody();
        return _json({'status': 'ok', 'current_value': body['current_value'] ?? g['current_value']});
      }
      if (tail == 'advice') return _json({'advice': ''});
      if (tail == 'history') return _json({'events': <Object>[]});
      if (tail == 'detail') return _json(g);
      return _json({'status': 'ok'});
    }

    // ---- folders extras ----
    if (path == 'v1/folders/reorder' && m == 'PATCH') return _json({'status': 'ok'});
    final folderSub = _sub(path, 'v1/folders/');
    if (folderSub != null && folderSub.$2.isNotEmpty) {
      final tail = folderSub.$2;
      if (tail == 'conversations' || tail == 'conversations/bulk-move') {
        return m == 'GET' ? _json(<Object>[]) : _json({'status': 'ok'});
      }
      return _json({'status': 'ok'});
    }

    // ---- v2 messages extras ----
    if (path == 'v2/initial-message' && m == 'POST') {
      final appId = q['app_id'] ?? '';
      final appName = appId.isEmpty ? '小蜗' : appId;
      return _json({
        'id': _uuid.v4(),
        'text': '你好，我是$appName。有什么可以帮你？',
        'sender': 'ai',
        'type': 'text',
        'created_at': DateTime.now().toIso8601String(),
      });
    }
    if (path == 'v2/voice-messages' && m == 'POST') {
      return _sse('data: 收到语音\n\ndone: \n\n');
    }
    if (path == 'v2/messages/share' && m == 'POST') {
      return _json({'share_token': 'local-share', 'status': 'ok'});
    }
    if (path.startsWith('v2/messages/shared/') && m == 'GET') return _json(<Object>[]);
    final msgSub = _sub(path, 'v2/messages/');
    if (msgSub != null && (msgSub.$2 == 'report' || msgSub.$2 == 'rating')) {
      return _json({'status': 'ok'});
    }
    if (path == 'v2/chat/generate-title' && m == 'POST') {
      return _json({'title': '新的对话'});
    }
    if (path == 'v2/chat/materialize-prompts' && m == 'POST') {
      return _json({'prompts': <Object>[]});
    }
    if (path == 'v1/chat/materialize-prompts' && m == 'POST') {
      return _json({'prompts': <Object>[]});
    }
    if (path == 'v1/chat/deferrals' && m == 'POST') return _json({'status': 'ok'});
    final receiptSub = _sub(path, 'v1/chat/receipts/');
    if (receiptSub != null && receiptSub.$2 == 'undo') return _json({'status': 'ok'});

    // ---- files ----
    if ((path == 'v2/files' || path == 'v2/files/video') && m == 'POST') {
      return _json({'file_id': _uuid.v4(), 'status': 'uploaded', 'url': ''});
    }

    // ---- apps extras ----
    if (path == 'v2/apps/search' && m == 'GET') {
      // GeneratedAppSearchResponse requires filters + pagination objects; the
      // chat page loads installed chat apps through this route.
      return _json({
        'data': <Object>[],
        'filters': {
          'capability': q['capability'],
          'category': q['category'],
          'installed_apps': q['installed_apps'] == 'true' ? true : null,
          'my_apps': q['my_apps'] == 'true' ? true : null,
          'query': q['query'],
          'rating': q['rating'] == null ? null : double.tryParse(q['rating']!),
          'sort': q['sort'] ?? 'popular',
        },
        'pagination': {'count': 0, 'hasNext': false, 'hasPrevious': false, 'limit': 50, 'offset': 0, 'total': 0},
      });
    }
    if (path.startsWith('v2/apps/capability/') && m == 'GET') {
      return _json({'data': <Object>[], 'groups': <Object>[], 'count': 0});
    }
    if (path == 'v1/app-capabilities' && m == 'GET') return _json(<Object>[]);
    if (path == 'v1/app-categories' && m == 'GET') return _json(<Object>[]);
    if (path == 'v1/app/thumbnails' && m == 'GET') return _json(<Object>[]);
    if (path == 'v1/apps/popular' && m == 'GET') return _json(<Object>[]);
    if (path == 'v1/apps/public/unapproved' && m == 'GET') return _json(<Object>[]);
    if ((path == 'v1/apps/enable' || path == 'v1/apps/disable') && m == 'POST') {
      return _json({'status': 'ok', 'app_id': q['app_id']});
    }
    if (path == 'v1/apps/review' && m == 'POST') return _json({'status': 'ok'});
    if (path.startsWith('v1/app/') && m == 'POST') {
      return _json({'status': 'ok', 'text': '', 'emoji': ''});
    }
    final appSub = _sub(path, 'v1/apps/');
    if (appSub != null && appSub.$2.isNotEmpty) {
      final tail = appSub.$2;
      if (tail == 'reviews') return _json(<Object>[]);
      if (tail == 'review' || tail == 'review/reply') return _json({'status': 'ok'});
      if (tail == 'keys' || tail == 'keys/scopes') {
        return m == 'GET' ? _json(<Object>[]) : _json({'keys': <Object>[]});
      }
      if (tail.startsWith('keys/')) return _json({'status': 'ok'});
      if (tail == 'subscription') return _json({'subscribed': false});
      if (tail == 'mcp' && m == 'POST') {
        // `v1/apps/{id}/mcp` (per-app transport alias) shares the registration
        // handler; the canonical client path `v1/apps/mcp` is dispatched by
        // Api before the app-id match.
        return registerMcp(req, readBody);
      }
      return _json({'status': 'ok'});
    }
    if (path.startsWith('v1/personas')) {
      return _json(<Object>[]);
    }

    // ---- tools (agent) ----
    // Every /v1/tools/* route returns the ToolResponse envelope
    // {tool_name, result_text, is_error} — the desktop agent executors read
    // result_text directly, so each handler formats model-readable text.
    if (path.startsWith('v1/tools/')) {
      return _toolRoute(req, path, q, readBody);
    }
    if (path == 'v1/agent/tools' && m == 'GET') {
      return _json({
        'tools': [for (final t in _agentToolSpecs) t.asWire()],
      });
    }
    if (path == 'v1/agent/execute-tool' && m == 'POST') {
      final body = await readBody();
      final name = body['tool_name'] as String?;
      final params = body['params'];
      AgentToolSpec? spec;
      for (final t in _agentToolSpecs) {
        if (t.name == name) spec = t;
      }
      if (spec == null) return _json({'error': 'unknown tool: $name'});
      try {
        return _json({'result': await spec.execute(this, params is Map<String, dynamic> ? params : {})});
      } catch (e) {
        return _json({'error': '$e'});
      }
    }

    // ---- speech profile ----
    if (path.startsWith('v3/speech-profile') || path.startsWith('v4/speech-profile')) {
      if (path.endsWith('/stt-availability') || path.endsWith('/status')) {
        return _json({'available': true, 'status': 'ready', 'provider': 'local'});
      }
      if (path.endsWith('/expand')) return _json({'words': <Object>[]});
      if (m == 'GET') return _json({'has_profile': false, 'words': <Object>[], 'status': 'ready'});
      return _json({'status': 'ok'});
    }
    if (path == 'v3/upload-audio' && m == 'POST') {
      return _json({'status': 'ok', 'sample_id': _uuid.v4()});
    }

    // ---- sync audio ----
    // The kept capture is the conversation's playback artifact: `/urls` hands
    // the app the dense-artifact wire shape its player already consumes, and
    // `/artifact` serves the WAV bytes. No kept audio stays a well-formed
    // empty answer, never a bare 404.
    final syncAudio = _sub(path, 'v1/sync/audio/');
    if (syncAudio != null) {
      final id = syncAudio.$1;
      final tail = syncAudio.$2;
      if (tail == 'urls') {
        final stamp = _conversations.get(id)?.conversationAudio;
        if (stamp == null) return _json({'audio_files': <Object>[]});
        final artifactUri = req.requestedUri.replace(path: '/v1/sync/audio/$id/artifact', query: '', fragment: '');
        return _json({
          'audio_files': <Object>[],
          'conversation_audio': {
            'status': 'cached',
            'signed_url': '$artifactUri',
            'content_type': 'audio/wav',
            'duration': stamp['duration'],
            'captured_duration': stamp['captured_duration'],
            'spans': stamp['spans'],
          },
        });
      }
      if (tail == 'artifact') {
        final audio = _conversations.conversationAudio(id);
        if (audio == null) return _json({'detail': 'Not Found'}, status: 404);
        final wav = SttClient.wrapWav(audio.pcm, sampleRate: audio.sampleRate);
        return Response.ok(wav, headers: {'content-type': 'audio/wav'});
      }
      if (tail == 'precache') {
        return _json({'status': 'ok', 'cached': _conversations.hasConversationAudio(id) ? 1 : 0});
      }
      return _json({'status': 'ok'});
    }

    // ---- knowledge graph ----
    if (path == 'v1/knowledge-graph') {
      if (m == 'GET') return _json({'nodes': <Object>[], 'edges': <Object>[]});
      if (m == 'DELETE') return Response(204);
      return _json({'status': 'ok'});
    }
    if (path == 'v1/knowledge-graph/rebuild' ||
        path == 'v1/knowledge-graph/extract' ||
        path == 'v1/knowledge-graph/canonical') {
      return _json({'status': 'ok', 'nodes': <Object>[], 'edges': <Object>[]});
    }
    if (path == 'v1/connectors/synthesize' && m == 'POST') {
      // Return-only connector synthesis (calendar / gmail / notes). The model
      // and prompts live here; the desktop clients format their own rows and
      // persist what comes back. Response shape is ConnectorSynthesisResponse:
      // {memories: [string], tasks: [{description, priority, due_at}], profile}.
      return _synthesizeConnectors(readBody);
    }

    // ---- users extras ----
    if (path == 'v1/users/me/usage' && m == 'GET') {
      return _json({'used': 0, 'limit': null, 'unlimited': true});
    }
    if (path == 'v1/users/available-languages' && m == 'GET') {
      return _json({
        'languages': ['zh', 'en'],
      });
    }
    if (path == 'v1/users/onboarding') {
      if (m == 'GET') return _json({'completed': true, 'step': 'done'});
      return _json({'status': 'ok'});
    }
    if (path == 'v1/users/transcription-preferences') {
      if (m == 'GET') return _json({'single_language_mode': false, 'vocabulary': <Object>[]});
      return _json({'status': 'ok'});
    }
    if (path == 'v1/users/training-data-opt-in') {
      return _json({'opted_in': false});
    }
    if (path == 'v1/users/store-recording-permission' && m == 'POST') {
      return _json({'status': 'ok'});
    }
    if (path == 'v1/users/daily-summary-settings') {
      if (m == 'GET') return _json({'enabled': true, 'time': '21:00'});
      return _json({'status': 'ok'});
    }
    if (path == 'v1/users/daily-summary-settings/test' && m == 'POST') {
      return _json({'status': 'ok'});
    }
    if (path == 'v1/users/daily-summaries/search' && m == 'GET') {
      final query = (q['query'] ?? '').toString();
      final limit = int.tryParse(q['limit'] ?? '') ?? 10;
      final hits = await _searchDailySummaries(query, limit: limit);
      return _json({'summaries': hits});
    }
    final dsSub = _sub(path, 'v1/users/daily-summaries/');
    if (dsSub != null && dsSub.$2.isNotEmpty) {
      if (dsSub.$2 == 'regenerate') {
        final s = await _users.buildDailySummary(dsSub.$1);
        _users.upsertDailySummary(s);
        return _json(s);
      }
      return _json({'status': 'ok'});
    }
    final personSub = _sub(path, 'v1/users/people/');
    if (personSub != null && personSub.$2.isNotEmpty) {
      final tail = personSub.$2;
      final personId = personSub.$1;
      if (tail == 'name' && m == 'PATCH') {
        final body = await readBody();
        _users.upsertPerson(personId, body['name'] as String? ?? '');
        return _json({'status': 'ok'});
      }
      if (tail == 'pinned') return _json({'status': 'ok'});
      if (tail == 'voice-matches' && m == 'GET') return _json({'matches': _voiceMatches(personId)});
      if (tail.startsWith('speech-samples')) {
        if (m == 'DELETE') {
          final index = int.tryParse(tail.split('/').last);
          if (index != null) _voiceprints.deleteSpeechSample(personId, index);
        }
        return _json({'status': 'ok'});
      }
      return _json({'status': 'ok'});
    }
    if (path == 'v1/users/export' && m == 'GET') {
      return _json({
        'uid': 'local-dev-user',
        'conversations': _conversations.list().map((c) => c.toJson()).toList(),
        'memories': _knowledge.listMemories().map((x) => x.toWire()).toList(),
      });
    }
    if (path == 'v1/users/delete-account') {
      return _json({'status': 'local_only_no_account'});
    }
    if (path == 'v1/users/deletion-status' && m == 'GET') {
      return _json({'status': 'active'});
    }
    if (path == 'v1/users/restore-account' && m == 'POST') {
      return _json({'status': 'ok'});
    }
    if (path == 'v1/users/geolocation' && m == 'POST') return _json({'status': 'ok'});
    if (path == 'v1/users/client-state' && m == 'GET') return _json(<String, dynamic>{});
    if (path == 'v1/users/assistant-settings' ||
        path == 'v1/users/voice-profile-settings' ||
        path == 'v1/users/notification-settings' ||
        path == 'v1/users/mentor-notification-settings' ||
        path == 'v1/users/location-context-consent' ||
        path == 'v1/users/private-cloud-sync' ||
        path == 'v1/users/release-channel' ||
        path == 'v1/users/preferences/app' ||
        path == 'v1/users/budget-choice') {
      if (m == 'GET') return _json(<String, dynamic>{});
      return _json({'status': 'ok'});
    }
    if (path == 'v1/users/me/byok-active') {
      return m == 'DELETE' ? Response(204) : _json({'active': false, 'keys': <Object>[]});
    }
    if (path == 'v1/users/me/paywall' && m == 'GET') {
      return _json({'paywalled': false, 'reason': 'local'});
    }
    if (path == 'v1/users/me/referral' && m == 'GET') {
      return _json({'code': 'LOCAL', 'credits': 0});
    }
    if (path.startsWith('v1/users/me/llm-usage') && m == 'GET') {
      return _json({'total': 0, 'top_features': <Object>[]});
    }
    if (path == 'v1/users/me/subscription' || path == 'v1/payments/subscription') {
      return _json({'plan': 'local', 'status': 'active', 'is_paid': false});
    }
    if (path == 'v1/fair-use/status' && m == 'GET') {
      return _json({'limited': false, 'reason': 'local'});
    }
    if (path.startsWith('v1/users/analytics/') && m == 'POST') {
      return _json({'status': 'ok'});
    }
    if (path.startsWith('v1/users/stats/') && m == 'GET') {
      return _json({'count': 0});
    }
    if (path.startsWith('v1/users/developer/')) return _json({'status': 'ok'});

    // ---- billing / payments / stripe / paypal: local = no billing ----
    if (path.startsWith('v1/payments/') ||
        path.startsWith('v1/stripe/') ||
        path.startsWith('v1/paypal/') ||
        path.startsWith('v1/payment-methods/') ||
        path.startsWith('v2/payments/') ||
        path.startsWith('v2/users/me/referral')) {
      if (m == 'GET') {
        return _json({'plans': <Object>[], 'status': 'local', 'subscribed': false});
      }
      return _json({'status': 'local', 'url': ''});
    }

    // ---- announcements / firmware / updates ----
    if (path.startsWith('v1/announcements')) {
      if (m == 'GET') return _json(<Object>[]);
      return _json({'status': 'ok'});
    }
    if (path.startsWith('v2/firmware/') && m == 'GET') {
      return _json({'version': 'local', 'url': ''});
    }

    // ---- episodes / review / entities / attention ----
    if (path == 'v1/episodes/live' && m == 'GET') return _json(null);
    if (path.startsWith('v1/episodes')) {
      if (m == 'GET') {
        return path == 'v1/episodes' ? _json(<Object>[]) : _json(null);
      }
      return _json({'status': 'ok'});
    }
    if (path == 'v1/entities' && m == 'GET') return _json(<Object>[]);
    if (path.startsWith('v1/entities/')) {
      return m == 'GET' ? _json({'entity': null, 'page': ''}) : _json({'status': 'ok'});
    }
    if (path.startsWith('v1/review/') || path.startsWith('v2/review/')) {
      if (m == 'GET') return _json(<Object>[]);
      return _json({'status': 'ok'});
    }
    if (path.startsWith('v1/pending-work') ||
        path.startsWith('v1/attention-items') ||
        path.startsWith('v1/what-matters-now') ||
        path.startsWith('v1/work-intents') ||
        path.startsWith('v1/proactivity/')) {
      if (m == 'GET') return _json(<Object>[]);
      return _json({'status': 'ok'});
    }

    // ---- screen activity / frames ----
    if (path == 'v1/screen-activity' || path == 'v1/screen-activity/summary') {
      return m == 'GET' ? _json({'items': <Object>[]}) : _json({'status': 'ok'});
    }
    if (path == 'v1/screen-activity/sync' && m == 'POST') {
      return _json({'status': 'ok', 'accepted': 0});
    }
    if (path.startsWith('v1/screen-frame-egress/') || path.startsWith('v1/frame-requests')) {
      if (m == 'GET') return _json(<Object>[]);
      return _json({'status': 'ok'});
    }

    // ---- speaker tag prompts ----
    if (path.startsWith('v1/speaker-tag-prompts')) {
      if (m == 'GET') return _json(<Object>[]);
      return _json({'status': 'ok'});
    }

    // ---- imports / integrations / messaging / phone / task-integrations ----
    if (path.startsWith('v1/import/')) {
      if (m == 'GET') return _json({'jobs': <Object>[]});
      return _json({'job_id': _uuid.v4(), 'status': 'queued'});
    }
    if (path.startsWith('v1/integrations/')) {
      if (m == 'GET') return _json({'connected': false, 'status': 'not_connected'});
      if (m == 'DELETE') return Response(204);
      return _json({'status': 'ok', 'oauth_url': ''});
    }
    if (path.startsWith('v1/messaging/')) {
      if (m == 'GET') return _json(<Object>[]);
      return _json({'status': 'ok'});
    }
    if (path.startsWith('v1/phone/')) {
      if (m == 'GET') return _json(<Object>[]);
      return _json({'status': 'ok'});
    }
    if (path.startsWith('v1/task-integrations') || path.startsWith('v1/task-intelligence')) {
      if (m == 'GET') return _json(<Object>[]);
      return _json({'status': 'ok'});
    }
    if (path.startsWith('v1/sync/')) {
      return _json({'status': 'ok'});
    }

    // ---- calendar ----
    if (path.startsWith('v1/calendar/')) {
      if (m == 'GET') return _json(<Object>[]);
      return _json({'status': 'ok'});
    }

    // ---- workstreams / wrapped / csat / jit / dev / mcp / device ----
    if (path.startsWith('v1/workstreams/')) {
      if (m == 'GET') return _json(<Object>[]);
      return _json({'status': 'ok'});
    }
    if (path.startsWith('v1/wrapped/')) {
      return _json({'year': q['year'] ?? '', 'sections': <Object>[]});
    }
    if (path.startsWith('v1/csat/')) {
      if (m == 'GET') return _json({'config': <String, dynamic>{}, 'ratings': <Object>[]});
      return _json({'status': 'ok'});
    }
    if (path.startsWith('v1/jit/')) {
      return _json({'status': 'ok', 'snapshot': null, 'decision': null});
    }
    if (path.startsWith('v1/dev/')) {
      if (path.contains('conversations') && m == 'GET') {
        return _json(_conversations.list().map((c) => c.toJson()).toList());
      }
      if (path.contains('memories') && m == 'GET') {
        return _json(_knowledge.listMemories().map((x) => x.toWire()).toList());
      }
      if (path.contains('action-items') && m == 'GET') {
        return _json({'action_items': _knowledge.listActionItems().map((a) => a.toWire()).toList()});
      }
      if (path.contains('goals') && m == 'GET') return _json(_users.listGoals());
      if (path.contains('folders') && m == 'GET') return _json(_users.listFolders());
      if (path.contains('people') && m == 'GET') return _json(_users.listPeople());
      if (path.contains('profile') && m == 'GET') return _json(_users.profile());
      if (path.contains('daily-summaries') && m == 'GET') {
        return _json({'summaries': _users.listDailySummaries()});
      }
      if (path.contains('keys')) {
        return m == 'GET' ? _json(<Object>[]) : _json({'key': 'local-dev-key'});
      }
      if (m == 'GET') return _json(<Object>[]);
      return _json({'status': 'ok'});
    }
    if (path == 'v1/mcp/keys' && m == 'GET') {
      // McpApi expects a bare list of key summaries; key management stays inert.
      return _json(<Object>[]);
    }
    if (path == 'v1/mcp' || path == 'v1/mcp/' || path == 'v1/mcp/sse') {
      // Streamable HTTP: JSON-RPC arrives as a POST body. The SSE upgrade
      // (GET) is not served, so non-POST answers 405 like a POST-only server.
      if (m != 'POST') return Response(405);
      return _mcpRpc(await readBody());
    }
    if (path.startsWith('v1/mcp/')) {
      // Other MCP sub-paths (transport aliases) keep the inert shell.
      return _json({
        'jsonrpc': '2.0',
        'result': {'tools': <Object>[]},
        'id': null,
      });
    }
    if (path.startsWith('v1/mobile/') || path.startsWith('v1/device')) {
      return _json({'status': 'ok'});
    }
    if (path.startsWith('v1/capture/')) return _json({'status': 'ok'});
    if (path == 'v2/capture-coverage' && m == 'GET') {
      return _json({'coverage': 'unknown'});
    }
    if (path == 'v1/home/feed/prepare' && m == 'POST') return _json({'status': 'ok'});
    if (path == 'v1/account/cutover/control' && m == 'GET') {
      // Full legacy-default projection: the client parses these fields
      // strictly (AccountCutoverControl.fromJson) and gates the whole app on
      // a complete document — `{"enabled": false}` reads as
      // "incomplete cutover control projection" and blocks the home screen.
      return _json({
        'state': 'legacy',
        'account_generation': 0,
        'ui_generation': 0,
        'api_generation': 0,
        'client_action': 'none',
        'offline_queue_instruction': 'none',
        'stranded_new_data': false,
        'legacy_writes_allowed': true,
        'product_traffic_allowed': true,
        'auth_bootstrap_reachable': true,
      });
    }
    if (path == 'v1/workflow-migrations/task-goal-links' && m == 'POST') {
      return _json({'status': 'ok', 'linked': 0});
    }

    return null;
  }

  /// Splits `<prefix><id>/<tail>` into (id, tail); tail '' when no sub-path.
  static (String, String)? _sub(String path, String prefix) {
    if (!path.startsWith(prefix)) return null;
    final rest = path.substring(prefix.length);
    if (rest.isEmpty) return null;
    final slash = rest.indexOf('/');
    return slash < 0 ? (rest, '') : (rest.substring(0, slash), rest.substring(slash + 1));
  }

  // ---- semantic conversation search ----

  /// The best chunk per conversation for [query]: semantic when the embed
  /// engine is installed, else keyword over the indexed chunk text. Null-free:
  /// an empty result is an empty list.
  Future<List<({String conversationId, String? title, String text, double? start, double? end})>>
  _semanticConversationChunks(String query, {int limit = 20}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];
    List<ChunkMatch>? ranked;
    try {
      final vector = (await _embed.embed([trimmed])).first;
      ranked = _semanticIndex.searchVector(vector, limit: limit);
    } catch (_) {
      // No embed engine (model not downloaded): fall through to keyword.
    }
    ranked ??= _semanticIndex.keywordChunks(trimmed, limit: limit);
    return [
      for (final m in ranked)
        (
          conversationId: m.conversationId,
          title: _conversations.get(m.conversationId)?.title,
          text: m.text,
          start: m.start,
          end: m.end,
        ),
    ];
  }

  /// Full conversation wire items for [query], each carrying `match_snippets`
  /// so the app's search page can show the matched line and seek to it.
  Future<List<Map<String, dynamic>>> _searchConversations(
    String query, {
    int limit = 10,
    bool includeDiscarded = true,
  }) async {
    final chunks = await _semanticConversationChunks(query, limit: limit);
    final out = <Map<String, dynamic>>[];
    for (final h in chunks) {
      final c = _conversations.get(h.conversationId);
      if (c == null) continue;
      if (!includeDiscarded && c.discarded) continue;
      final matched = _matchedTranscriptSegment(c.transcript, h.text, h.start, h.end, query);
      out.add(
        matched == null
            ? _withMatchSnippets(c.toJson(), h.text, h.start, h.end)
            : _withMatchSnippets(c.toJson(), matched.text.trim(), matched.start, matched.end),
      );
    }
    return out;
  }

  /// The original transcript sentence this timed chunk hit provably contains:
  /// the literal query appears in both chunk and sentence, and the whole
  /// sentence lies inside the chunk's text and non-empty time span. Earliest on
  /// repeats; null keeps the chunk snippet when the match cannot be proven.
  static TranscriptSegment? _matchedTranscriptSegment(
    List<TranscriptSegment>? segments,
    String chunkText,
    double? chunkStart,
    double? chunkEnd,
    String query,
  ) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty || segments == null) return null;
    if (chunkStart == null || chunkEnd == null) return null;
    if (!chunkStart.isFinite || !chunkEnd.isFinite) return null;
    if (chunkStart < 0 || chunkEnd <= chunkStart) return null;
    if (!chunkText.toLowerCase().contains(needle)) return null;
    TranscriptSegment? match;
    for (final s in segments) {
      if (!s.start.isFinite || !s.end.isFinite) continue;
      if (s.start < 0 || s.end <= s.start) continue;
      if (s.start < chunkStart || s.end > chunkEnd) continue;
      final text = s.text.trim();
      if (text.isEmpty || !text.toLowerCase().contains(needle)) continue;
      if (!chunkText.contains(text)) continue;
      if (match == null || s.start < match.start) match = s;
    }
    return match;
  }

  /// [Conversation] models for the agent tool, ranked like the search page.
  Future<List<Conversation>> _searchConversationModels(String query, {int limit = 20}) async {
    final chunks = await _semanticConversationChunks(query, limit: limit);
    final out = <Conversation>[];
    for (final h in chunks) {
      final c = _conversations.get(h.conversationId);
      if (c != null) out.add(c);
    }
    return out;
  }

  static Map<String, dynamic> _withMatchSnippets(Map<String, dynamic> wire, String text, double? start, double? end) =>
      {
        ...wire,
        'match_snippets': [
          {'text': text, 'start': start, 'end': end},
        ],
      };

  /// Action-item search: keyword over text, then semantic re-rank when an embed
  /// engine is present (items do not carry stored vectors, so the few candidates
  /// are embedded in one batch and scored against the query).
  Future<List<Map<String, dynamic>>> _searchActionItems(String query, {int limit = 20}) async {
    final trimmed = query.trim();
    final items = _knowledge.listActionItems();
    if (trimmed.isEmpty) return [for (final a in items.take(limit)) a.toWire()];
    final keyword = [
      for (final a in items)
        if (a.description.toLowerCase().contains(trimmed.toLowerCase())) a,
    ];
    final pool = keyword.isNotEmpty ? keyword : items;
    final ranked = await _rerank(pool.map((a) => (a, a.description)).toList(), trimmed);
    return [for (final a in ranked.take(limit)) a.toWire()];
  }

  /// Daily-summary search: keyword over headline/overview, semantic re-rank when
  /// an embed engine is present.
  Future<List<Map<String, dynamic>>> _searchDailySummaries(String query, {int limit = 10}) async {
    final trimmed = query.trim();
    final items = _users.listDailySummaries();
    Map<String, dynamic> text(Map<String, dynamic> s) => s;
    final keyword = [
      for (final s in items)
        if (((s['headline'] ?? '') as String).toLowerCase().contains(trimmed.toLowerCase()) ||
            ((s['overview'] ?? '') as String).toLowerCase().contains(trimmed.toLowerCase()))
          s,
    ];
    final pool = keyword.isNotEmpty ? keyword : items;
    final ranked = await _rerank([
      for (final s in pool) (s, '${s['headline'] ?? ''} ${s['overview'] ?? ''}'.trim()),
    ], trimmed);
    return ranked.take(limit).map(text).toList();
  }

  /// Orders [candidates] by cosine to [query] when the embed engine is present;
  /// falls back to input order on any error (no model, dimension mismatch).
  Future<List<T>> _rerank<T>(List<(T, String)> candidates, String query) async {
    if (candidates.isEmpty) return const [];
    try {
      final vectors = await _embed.embed([query, for (final c in candidates) c.$2]);
      if (vectors.length != candidates.length + 1) return [for (final c in candidates) c.$1];
      final q = _normalizeVec(vectors.first);
      if (q == null) return [for (final c in candidates) c.$1];
      final scored = <(T, double)>[];
      for (var i = 0; i < candidates.length; i++) {
        final v = _normalizeVec(vectors[i + 1]);
        if (v == null || v.length != q.length) {
          scored.add((candidates[i].$1, -2));
          continue;
        }
        var dot = 0.0;
        for (var j = 0; j < v.length; j++) {
          dot += v[j] * q[j];
        }
        scored.add((candidates[i].$1, dot));
      }
      scored.sort((a, b) => b.$2.compareTo(a.$2));
      return [for (final s in scored) s.$1];
    } catch (_) {
      return [for (final c in candidates) c.$1];
    }
  }

  static List<double>? _normalizeVec(List<double> v) {
    var norm = 0.0;
    for (final x in v) {
      norm += x * x;
    }
    if (norm <= 0 || !norm.isFinite) return null;
    final inv = 1.0 / sqrt(norm);
    return [for (final x in v) x * inv];
  }

  // ---- speaker assignment persistence ----

  Future<Response> _assignBulk(
    String conversationId,
    Request req,
    Future<Map<String, dynamic>> Function() readBody,
  ) async {
    final body = await readBody();
    final ids = (body['segment_ids'] as List? ?? const []).map((e) => e.toString()).toList();
    final assignType = (body['assign_type'] ?? 'person_id').toString();
    final value = body['value']?.toString();
    final changed = _conversations.applyBulk(conversationId, ids, assignType: assignType, value: value);
    // Learn a voiceprint for the person from the segments just named, if audio
    // is kept; expired audio simply leaves the name persisted without a print.
    if (assignType == 'person_id' && value != null && value.isNotEmpty) {
      await _learnVoiceprint(conversationId, value, ids);
    }
    return _json({'status': 'ok', 'applied': changed});
  }

  /// The recording-speakers GET: one member (the whole capture, offset 0) with
  /// every segment's identity/label provenance in the wire shape the app reads.
  Response _recordingSpeakersGET(String conversationId) {
    final conv = _conversations.get(conversationId);
    if (conv == null) return _json({'detail': 'Conversation not found'}, status: 404);
    final segments = _conversations.segments(conversationId);
    return _json({
      'enabled': true,
      'coverage': 'complete',
      'conversations': [
        {
          'id': conversationId,
          'recording_offset_seconds': 0,
          'transcript_segments': [
            for (final s in segments) {...s.toJson(), 'stream_speaker': s.speaker},
          ],
        },
      ],
    });
  }

  /// The recording-speakers PATCH: assign each selection's segments to the
  /// body's person (or the owner), persisting through `segment_ids`. Returns the
  /// per-conversation outcome shape the app's decoder enforces.
  Future<Response> _assignRecordingSpeakers(
    String conversationId,
    Request req,
    Future<Map<String, dynamic>> Function() readBody,
  ) async {
    final body = await readBody();
    final personId = body['person_id'] as String?;
    final isUser = body['is_user'] == true || personId == 'user';
    final selections = (body['selections'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    final outcomes = <Map<String, dynamic>>[];
    var applied = 0;
    for (final sel in selections) {
      final target = (sel['conversation_id'] ?? conversationId).toString();
      final ids = (sel['segment_ids'] as List? ?? const []).map((e) => e.toString()).toList();
      final changed = _conversations.applyBulk(
        target,
        ids,
        assignType: isUser ? 'is_user' : 'person_id',
        value: isUser ? null : personId,
      );
      applied += changed;
      outcomes.add({'conversation_id': target, 'applied_count': changed, 'error': null});
      if (!isUser && personId != null && personId.isNotEmpty) {
        await _learnVoiceprint(target, personId, ids);
      }
    }
    return _json({
      'enabled': true,
      'coverage': 'complete',
      'applied_count': applied,
      'conversations': outcomes.isEmpty
          ? [
              {'conversation_id': conversationId, 'applied_count': 0, 'error': null},
            ]
          : outcomes,
    });
  }

  /// Computes and merges a person's voiceprint from the segments just named,
  /// slicing the conversation's kept capture. No kept audio (expired) or no
  /// voiceprint engine is a no-op — the name still persists.
  Future<void> _learnVoiceprint(String conversationId, String personId, List<String> segmentIds) async {
    final surface = _voiceprintSurface();
    if (surface == null) return;
    final audio = _conversations.conversationAudio(conversationId);
    if (audio == null) return;
    final segments = _conversations.segments(conversationId);
    final wanted = <int>{
      for (final id in segmentIds)
        if (int.tryParse(id) != null) int.parse(id),
    };
    final embeddings = <List<double>>[];
    final taught = <(double, double)>[];
    for (final s in segments) {
      final rowId = int.tryParse(s.id ?? '');
      if (rowId == null || !wanted.contains(rowId)) continue;
      final slice = _slicePcm(audio.pcm, s.start, s.end, audio.sampleRate);
      if (slice.isEmpty) continue;
      try {
        final v = await surface.embed(slice, sampleRate: audio.sampleRate);
        if (v != null && v.isNotEmpty) {
          embeddings.add(v);
          taught.add((s.start, s.end));
        }
      } catch (_) {
        // One unusable slice does not drop the others.
      }
    }
    if (embeddings.isEmpty) return;
    final averaged = _averageVectors(embeddings);
    if (averaged == null) return;
    _voiceprints.mergeVoiceprint(personId, averaged);
    // One sample row per taught slice keeps "N samples" honest and lets the
    // person page play each one back individually.
    for (final span in taught) {
      _voiceprints.addSpeechSample(personId, conversationId, span.$1, span.$2);
    }
  }

  VoiceprintSurface? _voiceprintSurface() => _voiceprint;

  /// PCM slice in the byte domain, sample-aligned so a 16-bit sample is never
  /// split. Seconds are clamped to the buffer.
  static Uint8List _slicePcm(Uint8List pcm, double startSec, double endSec, int sampleRate) {
    final bytesPerSec = sampleRate * 2;
    final start = ((startSec * bytesPerSec / 2).round() * 2).clamp(0, pcm.length);
    final end = ((endSec * bytesPerSec / 2).round() * 2).clamp(start, pcm.length);
    return Uint8List.fromList(Uint8List.sublistView(pcm, start, end));
  }

  static List<double>? _averageVectors(List<List<double>> vectors) {
    if (vectors.isEmpty) return null;
    final dim = vectors.first.length;
    if (vectors.any((v) => v.length != dim)) return null;
    final out = List<double>.filled(dim, 0);
    for (final v in vectors) {
      for (var i = 0; i < dim; i++) {
        out[i] += v[i];
      }
    }
    for (var i = 0; i < dim; i++) {
      out[i] /= vectors.length;
    }
    final norm = _normalizeVec(out);
    return norm ?? out;
  }

  /// A person's `voice-matches`: unnamed voices in earlier conversations whose
  /// stored cluster print sounds like this person's learned voice.
  List<Map<String, dynamic>> _voiceMatches(String personId) {
    final conv = _conversations;
    return [
      for (final m in _voiceprints.voiceMatches(personId))
        {
          'conversation_id': m.conversationId,
          'speaker_id': _speakerIdOf(m.speaker),
          'started_at': (conv.get(m.conversationId)?.startedAt ?? DateTime.fromMillisecondsSinceEpoch(0))
              .toUtc()
              .toIso8601String(),
          'title': conv.get(m.conversationId)?.title ?? '',
          'segment_ids': _segmentIdsFor(conv, m.conversationId, m.speaker),
          'clip_start': m.start,
          'clip_end': m.end,
          'talk_seconds': m.talkSeconds,
          'match_level': m.score >= VoiceprintStore.matchThreshold ? 'match' : 'likely',
        },
    ];
  }

  static int _speakerIdOf(String speaker) {
    final m = RegExp(r'SPEAKER_(\d+)').firstMatch(speaker);
    return m == null ? 0 : int.tryParse(m.group(1)!) ?? 0;
  }

  static List<String> _segmentIdsFor(ConversationStore store, String conversationId, String speaker) => [
    for (final s in store.segments(conversationId))
      if (s.speaker == speaker && s.id != null) s.id!,
  ];

  // ---- agent tools (/v1/tools/* + /v1/agent/*) ----

  /// Dispatches `/v1/tools/*` into the shared tool handlers. Every answer is
  /// the ToolResponse envelope; `result_text` is formatted for a model, not
  /// for a screen.
  Future<Response> _toolRoute(
    Request req,
    String path,
    Map<String, String> q,
    Future<Map<String, dynamic>> Function() readBody,
  ) async {
    final m = req.method;
    final tail = path.substring('v1/tools/'.length);
    final limit = int.tryParse(q['limit'] ?? '') ?? 10;
    final offset = int.tryParse(q['offset'] ?? '') ?? 0;
    if (m == 'GET' && tail == 'memories') {
      return _toolEnvelope(
        'get_memories',
        _formatMemories(_knowledge.listMemories(limit: limit, offset: offset)),
        sources: _memorySources(_knowledge.listMemories(limit: limit, offset: offset)),
      );
    }
    if (m == 'POST' && tail == 'memories/search') {
      final body = await readBody();
      final hits = _knowledge.searchMemories(
        (body['query'] ?? '').toString(),
        limit: int.tryParse('${body['limit'] ?? 10}') ?? 10,
      );
      return _toolEnvelope('search_memories', _formatMemories(hits), sources: _memorySources(hits));
    }
    if (m == 'GET' && tail == 'conversations') {
      final items = _conversations.list(limit: limit, offset: offset);
      return _toolEnvelope('get_conversations', _formatConversations(items), sources: _conversationSources(items));
    }
    if (m == 'POST' && tail == 'conversations/search') {
      final body = await readBody();
      final query = (body['query'] ?? '').toString();
      final hits = await _searchConversationModels(query, limit: limit);
      return _toolEnvelope('search_conversations', _formatConversations(hits), sources: _conversationSources(hits));
    }
    if (m == 'POST' && tail == 'conversations/search-chunks') {
      final body = await readBody();
      final query = (body['query'] ?? '').toString();
      final chunks = await _semanticConversationChunks(query, limit: limit);
      final lines = [
        for (final h in chunks)
          '${h.title ?? h.conversationId}'
              '${h.start != null ? ' [${Duration(milliseconds: (h.start! * 1000).round()).inMinutes}:${(Duration(milliseconds: (h.start! * 1000).round()).inSeconds % 60).toString().padLeft(2, '0')}]' : ''}'
              ' ${h.text}',
      ];
      return _toolEnvelope(
        'search_conversation_chunks',
        lines.isEmpty ? '没有找到与 "$query" 相关的片段。' : lines.take(limit).map((l) => '· $l').join('\n'),
      );
    }
    if (m == 'GET' && tail == 'action-items') {
      return _toolEnvelope(
        'get_action_items',
        _formatActionItems(_knowledge.listActionItems(limit: limit, offset: offset)),
      );
    }
    if (m == 'POST' && tail == 'action-items') {
      final body = await readBody();
      final a = ActionItem(
        id: _uuid.v4(),
        description: (body['description'] ?? '').toString(),
        dueAt: body['due_at'] is String ? DateTime.tryParse(body['due_at'] as String) : null,
        conversationId: body['conversation_id'] as String?,
      );
      if (a.description.isEmpty) {
        return _toolEnvelope('create_action_item', 'description 不能为空。', isError: true);
      }
      _knowledge.upsertActionItem(a);
      return _toolEnvelope('create_action_item', '已创建待办：${a.description}');
    }
    final aiSub = _sub(tail, 'action-items/');
    if (m == 'PATCH' && aiSub != null && aiSub.$2.isEmpty) {
      final body = await readBody();
      final existing = _knowledge.getActionItem(aiSub.$1);
      if (existing == null) return _toolEnvelope('update_action_item', '待办不存在。', isError: true);
      final updated = ActionItem(
        id: existing.id,
        description: body['description'] as String? ?? existing.description,
        completed: body['completed'] as bool? ?? existing.completed,
        createdAt: existing.createdAt,
        completedAt: (body['completed'] as bool? ?? existing.completed) ? DateTime.now() : existing.completedAt,
        conversationId: existing.conversationId,
        dueAt: body['due_at'] is String ? DateTime.tryParse(body['due_at'] as String) : existing.dueAt,
        source: existing.source,
      );
      _knowledge.upsertActionItem(updated);
      return _toolEnvelope(
        'update_action_item',
        updated.completed ? '已完成：${updated.description}' : '已重开：${updated.description}',
      );
    }
    if (m == 'POST' && tail == 'calendar-events') {
      // No local calendar provider exists; the honest answer is an error
      // envelope, not a silent ok.
      return _toolEnvelope('create_calendar_event', '本地后端没有日历服务，日历事件未创建。', isError: true);
    }
    return _toolEnvelope(tail, '未知工具路由。', isError: true);
  }

  /// MCP Streamable-HTTP JSON-RPC dispatch for `POST /v1/mcp`. An external
  /// agent (Claude Code, Codex, Cursor) discovers the user's data tools and
  /// calls them here. Hand-rolled JSON-RPC: the shelf handler already owns the
  /// HTTP transport, so no MCP library rides along.
  Future<Response> _mcpRpc(Map<String, dynamic> req) async {
    final id = req['id'];
    final method = req['method'] as String? ?? '';
    final params = req['params'] is Map ? Map<String, dynamic>.from(req['params'] as Map) : <String, dynamic>{};
    // A notification (no id) gets an empty 200, never a result envelope.
    Response ok(Object? result) =>
        _json(id == null ? <String, dynamic>{} : {'jsonrpc': '2.0', 'result': result, 'id': id});
    Response fail(int code, String message) => _json({
      'jsonrpc': '2.0',
      'error': {'code': code, 'message': message},
      'id': id,
    });

    if (method.startsWith('notifications/')) return _json(<String, dynamic>{});
    if (method == 'initialize') {
      final requested = params['protocolVersion'] as String? ?? req['protocolVersion'] as String?;
      return ok({
        'protocolVersion': requested ?? '2025-11-25',
        'capabilities': {
          'tools': {'listChanged': false},
        },
        'serverInfo': {'name': 'xiaowo', 'version': '0.1.0'},
      });
    }
    if (method == 'tools/list') {
      return ok({
        'tools': [
          for (final t in _agentToolSpecs) {'name': t.name, 'description': t.description, 'inputSchema': t.parameters},
        ],
      });
    }
    if (method == 'tools/call') {
      final name = params['name'] as String?;
      AgentToolSpec? spec;
      for (final t in _agentToolSpecs) {
        if (t.name == name) spec = t;
      }
      if (spec == null) return fail(-32602, 'unknown tool: $name');
      final rawArgs = params['arguments'];
      final args = rawArgs is Map ? Map<String, dynamic>.from(rawArgs) : <String, dynamic>{};
      try {
        final text = await spec.execute(this, args);
        return ok({
          'content': [
            {'type': 'text', 'text': text},
          ],
          'isError': false,
        });
      } catch (e) {
        return fail(-32600, 'tool failed: $e');
      }
    }
    return fail(-32601, 'method not found: $method');
  }

  Response _toolEnvelope(String name, String text, {bool isError = false, List<Map<String, Object?>>? sources}) =>
      _json({
        'tool_name': name,
        'result_text': text,
        'is_error': isError,
        if (sources != null && sources.isNotEmpty) 'sources': sources,
      });

  String _formatMemories(List<Memory> items) {
    if (items.isEmpty) return '没有找到相关记忆。';
    return [for (var i = 0; i < items.length; i++) '${i + 1}. ${items[i].content}'].join('\n');
  }

  List<Map<String, Object?>> _memorySources(List<Memory> items) => [
    for (final m in items)
      {
        'kind': 'memory',
        'source_id': m.id,
        'title': m.content.length > 60 ? '${m.content.substring(0, 60)}…' : m.content,
        'preview': m.content,
        if (m.createdAt != null) 'created_at': m.createdAt!.toIso8601String(),
      },
  ];

  String _formatConversations(List<Conversation> items) {
    if (items.isEmpty) return '没有找到相关对话。';
    return [
      for (var i = 0; i < items.length; i++)
        '${i + 1}. ${items[i].title ?? items[i].startedAt.toIso8601String()} (${items[i].startedAt.toIso8601String()})',
    ].join('\n');
  }

  List<Map<String, Object?>> _conversationSources(List<Conversation> items) => [
    for (final c in items)
      {
        'kind': 'conversation',
        'source_id': c.id,
        'title': c.title ?? c.startedAt.toIso8601String(),
        'created_at': c.startedAt.toIso8601String(),
      },
  ];

  String _formatActionItems(List<ActionItem> items) {
    if (items.isEmpty) return '没有待办。';
    return [for (final a in items) '${a.completed ? '[x]' : '[ ]'} ${a.description}'].join('\n');
  }

  // ---- connector synthesis (/v1/connectors/synthesize) ----

  static const _connectorPrompt = '''
你是用户个人资料的整理助手。阅读下面来自 {source} 的原始条目，整理成三类输出，只输出严格的 JSON：
{"memories": ["值得长期记住的关于用户的稳定事实，1-3条"],
 "tasks": [{"description":"待办", "priority":"high|medium|low", "due_at":"ISO8601或空"}],
 "profile": "一句话用户职业/身份概括或空字符串"}
只输出 JSON。''';

  /// Formats the connector rows as a dense prompt, runs the local LLM, and
  /// maps the reply to the `ConnectorSynthesisResponse` shape both desktop
  /// clients read. Fail-open: an LLM error returns an empty synthesis, never a
  /// 5xx — the readers retry on their side.
  Future<Response> _synthesizeConnectors(Future<Map<String, dynamic>> Function() readBody) async {
    final body = await readBody();
    final source = (body['source'] ?? 'unknown').toString();
    final items = (body['items'] as List? ?? const [])
        .whereType<String>()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .take(200)
        .toList();
    if (items.isEmpty) {
      return _json({'memories': <Object>[], 'tasks': <Object>[], 'profile': ''});
    }
    final existing = (body['existing_memories'] as List? ?? const []).whereType<String>().toList();
    final prompt = _connectorPrompt.replaceFirst('{source}', source);
    final user = [
      '已知已有记忆（避免重复）：',
      if (existing.isEmpty) '无',
      ...existing.take(200),
      '---',
      '以下是要整理的条目：',
      ...items,
    ].join('\n');
    final Map<String, dynamic> parsed;
    try {
      final reply = await _llm.complete([
        {'role': 'system', 'content': prompt},
        {'role': 'user', 'content': user},
      ], temperature: 0.2);
      parsed = _extractConnectorJson(reply.content);
    } on LlmException {
      return _json({'memories': <Object>[], 'tasks': <Object>[], 'profile': ''});
    }
    final memoriesRaw = parsed['memories'];
    final memories = memoriesRaw is List
        ? memoriesRaw.whereType<String>().map((s) => s.trim()).where((s) => s.isNotEmpty).toList()
        : const <String>[];
    final tasksRaw = parsed['tasks'];
    final tasks = <Map<String, dynamic>>[];
    if (tasksRaw is List) {
      for (final t in tasksRaw) {
        if (t is! Map) continue;
        final description = '${t['description'] ?? ''}'.trim();
        if (description.isEmpty) continue;
        final priority = '${t['priority'] ?? ''}'.trim();
        final dueRaw = '${t['due_at'] ?? ''}'.trim();
        tasks.add({
          'description': description,
          'priority': priority == 'high' || priority == 'low' ? priority : 'medium',
          if (dueRaw.isNotEmpty) 'due_at': dueRaw,
        });
      }
    }
    return _json({'memories': memories, 'tasks': tasks, 'profile': (parsed['profile'] ?? '').toString()});
  }

  /// The outermost `{...}` decoded as a map; empty on prose.
  static Map<String, dynamic> _extractConnectorJson(String raw) {
    final start = raw.indexOf('{');
    final end = raw.lastIndexOf('}');
    if (start < 0 || end <= start) return {};
    try {
      final decoded = jsonDecode(raw.substring(start, end + 1));
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }
}

/// One agent-facing tool: the wire shape for `/v1/agent/tools` plus an
/// executor for `/v1/agent/execute-tool`, reusing the same handlers the
/// desktop `/v1/tools/*` routes serve.
class AgentToolSpec {
  const AgentToolSpec(this.name, this.description, this.parameters, this.execute);

  final String name;
  final String description;
  final Map<String, Object?> parameters;

  /// The argument-schema body the chat loop wraps into a `DeviceToolSpec`.
  Map<String, Object?> get inputSchema => parameters;
  final Future<String> Function(ExtraRoutes self, Map<String, dynamic> params) execute;

  Map<String, Object?> asWire() => {'name': name, 'description': description, 'parameters': parameters};
}

final List<AgentToolSpec> _agentToolSpecs = [
  AgentToolSpec(
    'get_memories',
    'List the user\'s saved memories, newest first.',
    {
      'type': 'object',
      'properties': {
        'limit': {'type': 'integer', 'description': 'Max items (default 10)'},
        'offset': {'type': 'integer'},
      },
    },
    (self, params) async => self._formatMemories(
      self._knowledge.listMemories(
        limit: int.tryParse('${params['limit'] ?? 10}') ?? 10,
        offset: int.tryParse('${params['offset'] ?? 0}') ?? 0,
      ),
    ),
  ),
  AgentToolSpec(
    'search_memories',
    'Search the user\'s memories by keyword.',
    {
      'type': 'object',
      'properties': {
        'query': {'type': 'string'},
        'limit': {'type': 'integer'},
      },
      'required': ['query'],
    },
    (self, params) async => self._formatMemories(
      self._knowledge.searchMemories('${params['query'] ?? ''}', limit: int.tryParse('${params['limit'] ?? 10}') ?? 10),
    ),
  ),
  AgentToolSpec(
    'get_conversations',
    'List the user\'s recorded conversations, newest first.',
    {
      'type': 'object',
      'properties': {
        'limit': {'type': 'integer'},
        'offset': {'type': 'integer'},
      },
    },
    (self, params) async => self._formatConversations(
      self._conversations.list(
        limit: int.tryParse('${params['limit'] ?? 10}') ?? 10,
        offset: int.tryParse('${params['offset'] ?? 0}') ?? 0,
      ),
    ),
  ),
  AgentToolSpec(
    'search_conversations',
    'Search conversation titles by keyword.',
    {
      'type': 'object',
      'properties': {
        'query': {'type': 'string'},
        'limit': {'type': 'integer'},
      },
      'required': ['query'],
    },
    (self, params) async {
      // Same semantic index the app's search page uses (Q's recall feature):
      // titles and transcripts, with a keyword fallback when no vector model is
      // installed. An untitled conversation is still findable by its words
      // (D-B7b-2); the old title-only substring match missed every untitled
      // phone capture.
      final query = '${params['query'] ?? ''}'.trim();
      final limit = int.tryParse('${params['limit'] ?? 20}') ?? 20;
      // D-B7c-5: return the matched transcript line too, not just the title/
      // start instant. Every phone conversation is untitled, so a bare title
      // list ("1. 2026-12-08T01:42...") gave the model nothing to point at —
      // it could not say *what* was found. The chunk text lets the final answer
      // cite the conversation's actual words.
      final chunks = await self._semanticConversationChunks(query, limit: limit);
      if (chunks.isEmpty) return '没有找到相关对话。';
      return [
        for (var i = 0; i < chunks.length; i++)
          '${i + 1}. ${chunks[i].title ?? chunks[i].conversationId} (${chunks[i].conversationId}): ${chunks[i].text}',
      ].join('\n');
    },
  ),
  AgentToolSpec(
    'search_conversation_chunks',
    'Search what was actually said in the user\'s conversations by meaning or '
        'keyword, returning the matched transcript lines. Use for questions like '
        '"did I ever mention ..."; each line names its conversation.',
    {
      'type': 'object',
      'properties': {
        'query': {'type': 'string'},
        'limit': {'type': 'integer'},
      },
      'required': ['query'],
    },
    (self, params) async {
      final query = '${params['query'] ?? ''}'.trim();
      final limit = int.tryParse('${params['limit'] ?? 20}') ?? 20;
      final chunks = await self._semanticConversationChunks(query, limit: limit);
      if (chunks.isEmpty) return '没有找到与 "$query" 相关的片段。';
      return [
        for (final h in chunks.take(limit))
          '· ${h.title ?? h.conversationId}'
              '${h.start != null ? ' [${(h.start! / 60).floor()}:${(h.start! % 60).floor().toString().padLeft(2, '0')}]' : ''}'
              ' ${h.text}',
      ].join('\n');
    },
  ),
  AgentToolSpec(
    'get_action_items',
    'List the user\'s to-do items.',
    {
      'type': 'object',
      'properties': {
        'limit': {'type': 'integer'},
        'offset': {'type': 'integer'},
      },
    },
    (self, params) async => self._formatActionItems(
      self._knowledge.listActionItems(
        limit: int.tryParse('${params['limit'] ?? 10}') ?? 10,
        offset: int.tryParse('${params['offset'] ?? 0}') ?? 0,
      ),
    ),
  ),
];

Response _json(Object? data, {int status = 200}) =>
    Response(status, body: jsonEncode(data), headers: {'content-type': 'application/json'});

Response _sse(String body) => Response.ok(
  Stream<List<int>>.value(utf8.encode(body)),
  headers: {'content-type': 'text/event-stream; charset=utf-8'},
);
