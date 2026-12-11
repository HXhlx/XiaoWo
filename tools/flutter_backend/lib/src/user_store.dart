import 'dart:convert';

import 'db.dart';
import 'llm_client.dart';
import 'provider_surfaces.dart';

/// User-scoped records: profile, people, goals, folders, daily summaries.
/// Backed by SQLite; profile/ai-profile live in the `settings` key/value store.
class UserStore {
  // ignore: prefer_initializing_formals
  UserStore(this._db, {LlmSurface? llm}) : _llm = llm;

  final LocalDb _db;

  /// The user-configured LLM (总管's model). Null in the standalone harness,
  /// where a recap falls back to the day's titles.
  final LlmSurface? _llm;

  // ---- profile ----
  Map<String, dynamic> profile() {
    final raw = _db.getSetting('user_profile');
    final stored = raw == null ? <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
    return {
      'uid': 'local-dev-user',
      'name': stored['name'] ?? '小蜗用户',
      'email': '',
      'company': stored['company'] ?? '',
      'job': stored['job'] ?? '',
      'motivation': stored['motivation'] ?? '',
      'use_case': stored['use_case'] ?? '',
      'time_zone': stored['time_zone'] ?? 'Asia/Shanghai',
      'created_at': stored['created_at'] ?? DateTime.now().toIso8601String(),
      'data_protection_level': 'local',
      'migration_status': <String, dynamic>{},
    };
  }

  Map<String, dynamic> updateProfile(Map<String, dynamic> patch) {
    final raw = _db.getSetting('user_profile');
    final stored = raw == null ? <String, dynamic>{} : jsonDecode(raw) as Map<String, dynamic>;
    stored.addAll(patch);
    _db.setSetting('user_profile', jsonEncode(stored));
    return profile();
  }

  // ---- ai profile ----
  Map<String, dynamic> aiProfile() {
    final raw = _db.getSetting('ai_profile');
    return raw == null ? {'profile_text': '', 'version': 0} : jsonDecode(raw) as Map<String, dynamic>;
  }

  Map<String, dynamic> setAiProfile(Map<String, dynamic> body) {
    final next = {
      'profile_text': body['profile_text'] as String? ?? body['text'] as String? ?? '',
      'version': (aiProfile()['version'] as int? ?? 0) + 1,
      'updated_at': DateTime.now().toIso8601String(),
    };
    _db.setSetting('ai_profile', jsonEncode(next));
    return next;
  }

  void deleteAiProfile() => _db.setSetting('ai_profile', jsonEncode(<String, dynamic>{}));

  // ---- people ----
  void upsertPerson(String id, String name) {
    _db.db.execute(
      'INSERT INTO people (id, name, created_at) VALUES (?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET name=excluded.name',
      [id, name, DateTime.now().toIso8601String()],
    );
  }

  List<Map<String, dynamic>> listPeople() =>
      _db.db.select('SELECT * FROM people ORDER BY created_at DESC').map<Map<String, dynamic>>(_personRow).toList();

  /// One person in the wire shape the app decodes (GeneratedPerson). The
  /// server-derived voice-learning fields are supplied by the caller (which
  /// owns the voiceprint store) via [voice]; without it the person is
  /// `unknown`, which the app renders as "not learned".
  Map<String, dynamic>? getPerson(String id, {Map<String, dynamic>? voice}) {
    final rows = _db.db.select('SELECT * FROM people WHERE id = ?', [id]);
    if (rows.isEmpty) return null;
    return {..._personRow(rows.first), ...?voice};
  }

  Map<String, dynamic> _personRow(Map<String, Object?> r) => {
    'id': r['id'],
    'name': r['name'],
    'created_at': r['created_at'],
    'updated_at': r['created_at'],
    'conversation_count': _conversationCountFor(r['id'] as String),
    'confidence': 'unknown',
    'voice_readiness': 'unknown',
    'voice_learning_state': 'unknown',
    'speech_samples': <String>[],
    'speech_samples_version': 3,
    'pinned': false,
  };

  int _conversationCountFor(String personId) =>
      _db.db.select('SELECT COUNT(DISTINCT conversation_id) AS n FROM transcript_segments WHERE person_id = ?', [
            personId,
          ]).first['n']
          as int? ??
      0;

  void deletePerson(String id) => _db.db.execute('DELETE FROM people WHERE id = ?', [id]);

  // ---- goals ----
  void upsertGoal(Map<String, dynamic> g) {
    final now = DateTime.now().toIso8601String();
    _db.db.execute(
      'INSERT INTO goals (id, title, status, desired_outcome, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET '
      'title=excluded.title, status=excluded.status, '
      'desired_outcome=excluded.desired_outcome, updated_at=excluded.updated_at',
      [
        g['id'],
        g['title'],
        g['status'] ?? 'active',
        g['desired_outcome'] ?? '',
        (g['created_at'] as String?) ?? now,
        now,
      ],
    );
  }

  Map<String, dynamic> _goalFromRow(Map<String, Object?> r) => {
    'id': r['id'],
    'goal_id': r['id'],
    'title': r['title'],
    'desired_outcome': r['desired_outcome'] ?? '',
    'status': r['status'] ?? 'active',
    'source': 'user',
    'created_at': r['created_at'],
    'updated_at': r['updated_at'],
    'goal_type': 'goal',
    'target_value': 1,
    'current_value': 0,
    'min_value': 0,
    'max_value': 1,
    'is_active': (r['status'] ?? 'active') == 'active',
    'success_criteria': <Object>[],
    'unit': '',
  };

  Map<String, dynamic>? getGoal(String id) {
    final rows = _db.db.select('SELECT * FROM goals WHERE id = ?', [id]);
    return rows.isEmpty ? null : _goalFromRow(rows.first);
  }

  /// `GET /v1/goals` returns the single current goal upstream.
  Map<String, dynamic>? currentGoal() {
    final rows = _db.db.select("SELECT * FROM goals WHERE status = 'active' ORDER BY created_at DESC LIMIT 1");
    return rows.isEmpty ? null : _goalFromRow(rows.first);
  }

  List<Map<String, dynamic>> listGoals() => _db.db
      .select('SELECT * FROM goals ORDER BY created_at DESC')
      .map<Map<String, dynamic>>((r) => _goalFromRow(r))
      .toList();

  void deleteGoal(String id) => _db.db.execute('DELETE FROM goals WHERE id = ?', [id]);

  // ---- folders ----
  void upsertFolder(Map<String, dynamic> f) {
    final now = DateTime.now().toIso8601String();
    _db.db.execute(
      'INSERT INTO folders (id, name, color, description, icon, created_at, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET '
      'name=excluded.name, color=excluded.color, description=excluded.description, '
      'icon=excluded.icon, updated_at=excluded.updated_at',
      [
        f['id'],
        f['name'],
        f['color'] ?? '#6B7280',
        f['description'] ?? '',
        f['icon'] ?? '',
        (f['created_at'] as String?) ?? now,
        now,
      ],
    );
  }

  Map<String, dynamic> _folderFromRow(Map<String, Object?> r) => {
    'id': r['id'],
    'name': r['name'],
    'color': r['color'] ?? '#6B7280',
    'description': r['description'] ?? '',
    'icon': r['icon'] ?? '',
    'created_at': r['created_at'],
    'updated_at': r['updated_at'],
    'conversation_count': 0,
    'is_default': false,
    'is_system': false,
    'order': 0,
  };

  List<Map<String, dynamic>> listFolders() => _db.db
      .select('SELECT * FROM folders ORDER BY created_at ASC')
      .map<Map<String, dynamic>>((r) => _folderFromRow(r))
      .toList();

  Map<String, dynamic>? getFolder(String id) {
    final rows = _db.db.select('SELECT * FROM folders WHERE id = ?', [id]);
    return rows.isEmpty ? null : _folderFromRow(rows.first);
  }

  void deleteFolder(String id) => _db.db.execute('DELETE FROM folders WHERE id = ?', [id]);

  // ---- daily summaries ----
  void upsertDailySummary(Map<String, dynamic> s) {
    _db.db.execute(
      'INSERT INTO daily_summaries (id, date, content, created_at) VALUES (?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET content=excluded.content, date=excluded.date',
      [s['id'], s['date'], jsonEncode(s), (s['created_at'] as String?) ?? DateTime.now().toIso8601String()],
    );
  }

  List<Map<String, dynamic>> listDailySummaries({int limit = 30, int offset = 0}) => _db.db
      .select('SELECT content FROM daily_summaries ORDER BY date DESC LIMIT ? OFFSET ?', [limit, offset])
      .map<Map<String, dynamic>>((r) => jsonDecode(r['content'] as String) as Map<String, dynamic>)
      .toList();

  /// The stored summary for [date], or null when none was generated yet.
  Map<String, dynamic>? storedDailySummary(String date) {
    final rows = _db.db.select('SELECT content FROM daily_summaries WHERE date = ? LIMIT 1', [date]);
    return rows.isEmpty ? null : jsonDecode(rows.first['content'] as String) as Map<String, dynamic>;
  }

  /// Auto-generates the previous day's recap once per day, the first time the
  /// app asks for the recap list. Idempotent: an existing yesterday recap (or a
  /// day with no conversations) writes nothing. Returns the summary when it
  /// generated one this call, else null.
  ///
  /// The "once a day" guard is stored per date in `settings`, so two Home-opens
  /// in one day never regenerate and a day with no recordings never hammers
  /// the model.
  Future<Map<String, dynamic>?> ensureYesterdayRecap({DateTime? now}) async {
    final today = now ?? DateTime.now();
    final yesterday = today.subtract(const Duration(days: 1)).toIso8601String().substring(0, 10);
    final guardKey = 'daily_recap_auto:$yesterday';
    if (_db.getSetting(guardKey) == 'done') return null;
    if (storedDailySummary(yesterday) != null) {
      _db.setSetting(guardKey, 'done');
      return null;
    }
    // Mark first so a same-day failure is not retried on every Home open.
    _db.setSetting(guardKey, 'done');
    final has = _db.db.select("SELECT 1 FROM conversations WHERE started_at LIKE ? AND discarded = 0 LIMIT 1", [
      '$yesterday%',
    ]).isNotEmpty;
    if (!has) return null;
    final summary = await buildDailySummary(yesterday);
    upsertDailySummary(summary);
    return summary;
  }

  /// Built when a summary for [date] is requested but absent: derived from the
  /// conversations captured that day, so the client always has a payload.
  ///
  /// With an LLM card the day's transcript is summarized into the recap fields
  /// (headline/overview/stats/highlights/action items/decisions/nuggets/open
  /// questions). Without one — or if the model fails twice — it falls back to
  /// the day's titles. The output shape is exactly what the app's
  /// `GeneratedDailySummaryResponse` decoder reads.
  Future<Map<String, dynamic>> buildDailySummary(String date) async {
    final rows = _db.db.select(
      'SELECT id, title, started_at, finished_at, status FROM conversations '
      'WHERE started_at LIKE ? AND discarded = 0 ORDER BY started_at ASC',
      ['$date%'],
    );
    if (rows.isEmpty) return _emptySummary(date);

    // Titles/stats are always available, LLM or not.
    final titles = <String>[];
    final convIds = <String>[];
    var durationMinutes = 0;
    for (final r in rows) {
      final id = r['id'] as String;
      convIds.add(id);
      titles.add((r['title'] as String?)?.trim().isNotEmpty == true ? r['title'] as String : '未命名对话');
      final started = DateTime.tryParse(r['started_at'] as String? ?? '');
      final finished = DateTime.tryParse(r['finished_at'] as String? ?? '');
      if (started != null && finished != null && finished.isAfter(started)) {
        durationMinutes += finished.difference(started).inMinutes;
      }
    }
    final dayStats = <String, dynamic>{
      'total_conversations': rows.length,
      'total_duration_minutes': durationMinutes,
      'action_items_count': 0,
      'summarized_conversations': 0,
    };

    final llm = _llm;
    if (llm != null) {
      final transcript = _dayTranscript(rows);
      if (transcript.trim().isNotEmpty) {
        final parsed = await _summarizeWithLlm(llm, date, transcript, titles);
        if (parsed != null) {
          return _wireSummary(
            date: date,
            headline: (parsed['headline'] as String?)?.trim() ?? '',
            overview: (parsed['overview'] as String?)?.trim() ?? '',
            dayEmoji: (parsed['day_emoji'] as String?) ?? '📝',
            stats: {...dayStats, 'summarized_conversations': rows.length},
            highlights: _highlightsFrom(parsed['highlights'], convIds),
            actionItems: _actionItemsFrom(parsed['action_items'], convIds.first),
            decisions: _decisionsFrom(parsed['decisions_made'], convIds.first),
            nuggets: _nuggetsFrom(parsed['knowledge_nuggets'], convIds.first),
            questions: _questionsFrom(parsed['unresolved_questions'], convIds.first),
          );
        }
      }
    }

    // Fallback: the day's titles, valid wire shape so the app still renders.
    return _wireSummary(
      date: date,
      headline: '${titles.length} 段对话',
      overview: titles.join('；'),
      dayEmoji: '📝',
      stats: dayStats,
      highlights: [
        for (var i = 0; i < titles.length; i++)
          {
            'topic': titles[i],
            'emoji': '💬',
            'summary': '',
            'conversation_ids': [convIds[i]],
          },
      ],
      actionItems: const [],
      decisions: const [],
      nuggets: const [],
      questions: const [],
    );
  }

  Map<String, dynamic> _emptySummary(String date) => _wireSummary(
    date: date,
    headline: '这一天没有记录',
    overview: '',
    dayEmoji: '📝',
    stats: const {'total_conversations': 0, 'total_duration_minutes': 0, 'action_items_count': 0},
    highlights: const [],
    actionItems: const [],
    decisions: const [],
    nuggets: const [],
    questions: const [],
  );

  static const int _maxTranscriptChars = 12000;

  /// The day's transcript text, clipped to [_maxTranscriptChars] so a long day
  /// does not blow the model's context. Newest conversations are kept; the head
  /// of the clip is trimmed when over budget.
  String _dayTranscript(List<Map<String, Object?>> rows) {
    final buf = StringBuffer();
    for (final r in rows) {
      final id = r['id'] as String;
      final title = (r['title'] as String?)?.trim();
      final segs = _db.db.select('SELECT text FROM transcript_segments WHERE conversation_id = ? ORDER BY start ASC', [
        id,
      ]);
      if (segs.isEmpty) continue;
      buf.write(title != null && title.isNotEmpty ? '【$title】' : '【对话】');
      buf.write('\n');
      for (final s in segs) {
        buf.write('${s['text'] as String? ?? ''}\n');
      }
      buf.write('\n');
    }
    final text = buf.toString();
    if (text.length <= _maxTranscriptChars) return text;
    return text.substring(text.length - _maxTranscriptChars);
  }

  static const _recapPrompt = '''
你是一个每日回顾助手。阅读下面这一天的对话转写，输出严格的 JSON（不要任何解释，不要代码块标记）：
{
  "headline": "不超过20字的今日标题",
  "overview": "两三句话的概述",
  "day_emoji": "一个表情",
  "highlights": [{"topic": "话题", "emoji": "表情", "summary": "一句总结"}],
  "action_items": [{"description": "待办", "priority": "high|medium|low"}],
  "decisions_made": [{"decision": "做出的决定"}],
  "knowledge_nuggets": [{"insight": "学到的"}],
  "unresolved_questions": [{"question": "没解决的问题"}]
}
各列表可为空数组。只输出 JSON。''';

  /// One LLM recap attempt plus a single retry on failure. Returns the parsed
  /// object or null (the caller then falls back to titles). Errors never throw.
  Future<Map<String, dynamic>?> _summarizeWithLlm(
    LlmSurface llm,
    String date,
    String transcript,
    List<String> titles,
  ) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final reply = await llm.complete([
          {'role': 'system', 'content': _recapPrompt},
          {'role': 'user', 'content': '日期：$date\n\n$transcript'},
        ], temperature: 0.3);
        final parsed = _extractJsonObject(reply.content);
        if (parsed.isNotEmpty) return parsed;
      } on LlmException {
        // retry once, then give up
      } catch (_) {
        // An unexpected engine error is treated the same as an LLM failure.
      }
    }
    return null;
  }

  static Map<String, dynamic> _wireSummary({
    required String date,
    required String headline,
    required String overview,
    required String dayEmoji,
    required Map<String, dynamic> stats,
    required List<Map<String, dynamic>> highlights,
    required List<Map<String, dynamic>> actionItems,
    required List<Map<String, dynamic>> decisions,
    required List<Map<String, dynamic>> nuggets,
    required List<Map<String, dynamic>> questions,
  }) => {
    'id': 'summary-$date',
    'date': date,
    'created_at': DateTime.now().toUtc().toIso8601String(),
    'headline': headline.isEmpty ? '今日回顾' : headline,
    'overview': overview,
    'day_emoji': dayEmoji.isEmpty ? '📝' : dayEmoji,
    'stats': stats,
    'highlights': highlights,
    'action_items': actionItems,
    'decisions_made': decisions,
    'knowledge_nuggets': nuggets,
    'unresolved_questions': questions,
    'locations': <Object>[],
    'memories_learned': <Object>[],
  };

  static List<Map<String, dynamic>> _highlightsFrom(Object? raw, List<String> convIds) {
    if (raw is! List) return const [];
    final out = <Map<String, dynamic>>[];
    for (final entry in raw) {
      if (entry is Map) {
        out.add({
          'topic': (entry['topic'] ?? '').toString(),
          'emoji': (entry['emoji'] ?? '💡').toString(),
          'summary': (entry['summary'] ?? '').toString(),
          'conversation_ids': const <String>[],
        });
      }
    }
    return out;
  }

  static List<Map<String, dynamic>> _actionItemsFrom(Object? raw, String conversationId) {
    if (raw is! List) return const [];
    return [
      for (final entry in raw)
        if (entry is Map)
          {
            'description': (entry['description'] ?? '').toString(),
            'priority': (entry['priority'] ?? 'medium').toString(),
            'completed': false,
            'source_conversation_id': conversationId,
          },
    ];
  }

  static List<Map<String, dynamic>> _decisionsFrom(Object? raw, String conversationId) {
    if (raw is! List) return const [];
    return [
      for (final entry in raw)
        if (entry is Map && (entry['decision'] ?? '').toString().isNotEmpty)
          {'decision': entry['decision'].toString(), 'conversation_id': conversationId},
    ];
  }

  static List<Map<String, dynamic>> _nuggetsFrom(Object? raw, String conversationId) {
    if (raw is! List) return const [];
    return [
      for (final entry in raw)
        if (entry is Map && (entry['insight'] ?? '').toString().isNotEmpty)
          {'insight': entry['insight'].toString(), 'conversation_id': conversationId},
    ];
  }

  static List<Map<String, dynamic>> _questionsFrom(Object? raw, String conversationId) {
    if (raw is! List) return const [];
    return [
      for (final entry in raw)
        if (entry is Map && (entry['question'] ?? '').toString().isNotEmpty)
          {'question': entry['question'].toString(), 'conversation_id': conversationId},
    ];
  }

  /// Tolerates fenced code blocks, surrounding prose, and a reply that holds
  /// SEVERAL JSON objects (a translation-style model interleaves prose and more
  /// than one `{…}` snippet). The old first-`{`..last-`}` span is invalid JSON
  /// as soon as two objects appear, so every recap field was lost and the day
  /// silently fell back to titles (C7 / B7c D-B7c-6). Prefer the first balanced
  /// object that carries a recap key; then any balanced object; then the
  /// outermost span as a last resort.
  static Map<String, dynamic> _extractJsonObject(String content) {
    const recapKeys = {
      'headline',
      'overview',
      'day_emoji',
      'highlights',
      'action_items',
      'decisions_made',
      'knowledge_nuggets',
      'unresolved_questions',
    };
    Map<String, dynamic>? firstAny;
    Map<String, dynamic>? best;
    var bestScore = 0;
    for (final block in _balancedObjects(content)) {
      final dynamic decoded;
      try {
        decoded = jsonDecode(block);
      } catch (_) {
        continue;
      }
      if (decoded is! Map<String, dynamic>) continue;
      firstAny ??= decoded;
      final score = decoded.keys.where(recapKeys.contains).length;
      // The real recap carries many recap keys; a stray example snippet has one
      // or two. Prefer the richest object, tie-break by first appearance.
      if (score > bestScore) {
        bestScore = score;
        best = decoded;
      }
    }
    if (best != null) return best;
    if (firstAny != null) return firstAny;
    // Outermost span fallback (single-object reply wrapped in prose).
    final start = content.indexOf('{');
    final end = content.lastIndexOf('}');
    if (start < 0 || end <= start) return const {};
    try {
      final decoded = jsonDecode(content.substring(start, end + 1));
      return decoded is Map<String, dynamic> ? decoded : const {};
    } catch (_) {
      return const {};
    }
  }

  /// Every balanced `{…}` substring in [content], in order, ignoring braces
  /// inside JSON strings. Mirrors the device tool parser's brace matcher.
  static Iterable<String> _balancedObjects(String content) sync* {
    var i = 0;
    while (i < content.length) {
      final start = content.indexOf('{', i);
      if (start < 0) break;
      var depth = 0;
      var inString = false;
      var escaped = false;
      var closed = -1;
      for (var j = start; j < content.length; j++) {
        final ch = content[j];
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
          if (depth == 0) {
            closed = j;
            break;
          }
        }
      }
      if (closed < 0) break;
      yield content.substring(start, closed + 1);
      i = closed + 1;
    }
  }

  /// Local build: all cloud feature flags are off; returns an empty map so the
  /// client falls back to its default behavior everywhere.
  Map<String, dynamic> flags() => {'flags': <String, dynamic>{}};
}
