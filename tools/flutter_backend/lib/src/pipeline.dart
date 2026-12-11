import 'dart:convert';

import 'package:uuid/uuid.dart';

import 'conversation.dart';
import 'knowledge.dart';
import 'llm_client.dart';
import 'provider_surfaces.dart';
import 'store.dart';

/// Local stand-in for Omi's conversations-v3 processing pipeline (Cloud Tasks
/// reconcile + `utils/conversations/v3/service.py`). When a conversation lands,
/// generate structured notes and extract memories in-process via the local LLM.
class ConversationPipeline {
  // Named params cannot be private fields in Dart; initialization list required.
  // ignore_for_file: prefer_initializing_formals
  ConversationPipeline({
    required ConversationStore conversations,
    required KnowledgeStore knowledge,
    required LlmSurface llm,
    EmbedSurface? embed,
  }) : _conversations = conversations,
       _knowledge = knowledge,
       _llm = llm,
       _embed = embed;

  // Constructor names stay unprefixed for call-site clarity; fields private.
  final ConversationStore _conversations;
  final KnowledgeStore _knowledge;
  final LlmSurface _llm;

  /// On-device embedding: every extracted memory gets a vector so semantic
  /// search finds it. Null (no local-embed card) leaves embeddings unset.
  final EmbedSurface? _embed;
  static const _uuid = Uuid();

  static const _notesPrompt = '''
你是一个对话记录助理。阅读下面的对话转写，输出严格的 JSON（不要任何解释文字）：
{"title": "不超过20字的标题", "overview": "两句话概述", "action_items": ["待办事项，可空"]}
只输出 JSON。''';

  static const _memoryPrompt = '''
从下面的对话转写中抽取值得长期记住的关于用户的稳定事实（偏好、人物关系、长期计划）。
输出严格的 JSON 数组：["事实1", "事实2"]。若没有，输出 []。只输出 JSON。''';

  /// Runs notes + memory extraction + the enabled conversation-processing
  /// apps for one conversation. Idempotent: marks the conversation `completed`
  /// and writes `structured` notes (with `apps_results`) back.
  Future<PipelineResult> process(String conversationId) async {
    final conv = _conversations.get(conversationId);
    if (conv == null) {
      return PipelineResult(conversationId: conversationId, processed: false);
    }
    final transcript = _transcriptText(conv);
    if (transcript.trim().isEmpty) {
      return PipelineResult(conversationId: conversationId, processed: false);
    }

    final notes = await _notes(transcript);
    final memories = await _memories(transcript, conversationId);
    final items = _actionItems(notes, conversationId);
    final appResults = await _runApps(transcript);

    // Upsert first: it writes a null `structured`, so the notes payload has to
    // land after it or it is wiped.
    _conversations.upsert(
      Conversation(
        id: conv.id,
        startedAt: conv.startedAt,
        finishedAt: conv.finishedAt ?? DateTime.now(),
        status: 'completed',
        source: conv.source,
        language: conv.language,
        title: conv.title ?? notes['title'] as String?,
        visibility: conv.visibility,
        discarded: conv.discarded,
        geolocation: conv.geolocation,
      ),
    );
    _conversations.setStructured(conversationId, {
      ...notes,
      'apps_results': appResults,
    });

    return PipelineResult(
      conversationId: conversationId,
      processed: true,
      memories: memories.length,
      actionItems: items.length,
    );
  }

  /// Runs one conversation-processing app on demand (the `reprocess?app_id=`
  /// path) and folds its result into `structured.apps_results`. Returns the
  /// new entry, or null when the app is unknown or the call fails.
  Future<Map<String, dynamic>?> processApp(
    String conversationId,
    String appId,
  ) async {
    final conv = _conversations.get(conversationId);
    if (conv == null) return null;
    final transcript = _transcriptText(conv);
    if (transcript.trim().isEmpty) return null;
    final app = _appById(appId);
    if (app == null) return null;
    final result = await _runApp(app, transcript);
    if (result == null) return null;

    final existing = conv.structured ?? const <String, dynamic>{};
    final merged = [
      for (final r in (existing['apps_results'] as List? ?? const []))
        if (r is Map && r['app_id'] != appId) Map<String, dynamic>.from(r),
      result,
    ];
    _conversations.setStructured(conversationId, {
      ...existing,
      'apps_results': merged,
    });
    return result;
  }

  /// Every enabled catalog app that processes a conversation's transcript.
  Future<List<Map<String, dynamic>>> _runApps(String transcript) async {
    final enabled = _conversations.enabledAppIds().toSet();
    final out = <Map<String, dynamic>>[];
    for (final app in _conversations.appCatalog) {
      if (!_isConversationProcessing(app)) continue;
      if (!enabled.contains(app['id'])) continue;
      final result = await _runApp(app, transcript);
      if (result != null) out.add(result);
    }
    return out;
  }

  Future<Map<String, dynamic>?> _runApp(
    Map<String, dynamic> app,
    String transcript,
  ) async {
    try {
      final reply = await _llm.complete([
        {'role': 'system', 'content': _appPrompt(app)},
        {'role': 'user', 'content': transcript},
      ], temperature: 0.3);
      final content = reply.content.trim();
      if (content.isEmpty) return null;
      return {'app_id': app['id'], 'content': content};
    } on LlmException {
      return null;
    }
  }

  Map<String, dynamic>? _appById(String appId) {
    for (final a in _conversations.appCatalog) {
      if (a['id'] == appId) return a;
    }
    return null;
  }

  static bool _isConversationProcessing(Map<String, dynamic> app) {
    final caps = app['capabilities'];
    return caps is List && caps.contains('conversation_processing');
  }

  static String _appPrompt(Map<String, dynamic> app) {
    final name = app['name'] ?? app['id'];
    final description = app['description'] ?? '';
    return '你是「$name」。$description\n'
        '阅读下面的对话转写并完成你的职责，用简明、结构清晰的中文输出结果，不要复述角色设定。';
  }

  Future<Map<String, dynamic>> _notes(String transcript) async {
    try {
      final reply = await _llm.complete([
        {'role': 'system', 'content': _notesPrompt},
        {'role': 'user', 'content': transcript},
      ], temperature: 0.2);
      return _extractJsonObject(reply.content);
    } on LlmException {
      return {'title': null, 'overview': '', 'action_items': <String>[]};
    }
  }

  Future<List<Memory>> _memories(
    String transcript,
    String conversationId,
  ) async {
    List<String> facts;
    try {
      final reply = await _llm.complete([
        {'role': 'system', 'content': _memoryPrompt},
        {'role': 'user', 'content': transcript},
      ], temperature: 0.1);
      facts = _extractJsonArray(reply.content);
    } on LlmException {
      return const [];
    }
    final created = <Memory>[];
    // Batch-embed all facts at once — one engine pass, not N.
    final texts = [for (final f in facts) f.trim()]
        .where((t) => t.isNotEmpty)
        .toList();
    List<List<double>>? vectors;
    if (_embed != null && texts.isNotEmpty) {
      try {
        vectors = await _embed.embed(texts);
      } catch (_) {
        // embedding is an enhancement, never a blocker: store without vectors.
      }
    }
    for (var i = 0; i < texts.length; i++) {
      final m = Memory(
        id: _uuid.v4(),
        content: texts[i],
        category: 'interesting',
        createdAt: DateTime.now(),
        sourceConversationId: conversationId,
        embedding: vectors != null && i < vectors.length ? vectors[i] : null,
      );
      _knowledge.upsertMemory(m);
      created.add(m);
    }
    return created;
  }

  List<ActionItem> _actionItems(
    Map<String, dynamic> notes,
    String conversationId,
  ) {
    final raw = notes['action_items'];
    if (raw is! List) return const [];
    final created = <ActionItem>[];
    for (final item in raw) {
      final text = item.toString().trim();
      if (text.isEmpty) continue;
      final a = ActionItem(
        id: _uuid.v4(),
        description: text,
        createdAt: DateTime.now(),
        conversationId: conversationId,
        source: 'conversation',
      );
      _knowledge.upsertActionItem(a);
      created.add(a);
    }
    return created;
  }

  static String _transcriptText(Conversation c) => (c.transcript ?? const [])
      .map((s) => '${s.isUser ? '用户' : s.speaker}: ${s.text}')
      .join('\n');

  /// Tolerates fenced code blocks and surrounding prose: takes the outermost
  /// `{...}`.
  static Map<String, dynamic> _extractJsonObject(String raw) {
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

  static List<String> _extractJsonArray(String raw) {
    final start = raw.indexOf('[');
    final end = raw.lastIndexOf(']');
    if (start < 0 || end <= start) return const [];
    try {
      final decoded = jsonDecode(raw.substring(start, end + 1));
      if (decoded is! List) return const [];
      return decoded.whereType<String>().toList();
    } catch (_) {
      return const [];
    }
  }
}

class PipelineResult {
  PipelineResult({
    required this.conversationId,
    required this.processed,
    this.memories = 0,
    this.actionItems = 0,
  });

  final String conversationId;
  final bool processed;
  final int memories;
  final int actionItems;
}
