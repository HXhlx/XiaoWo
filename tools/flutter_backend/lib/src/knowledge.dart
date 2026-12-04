import 'dart:convert';
import 'dart:math' show sqrt;

import 'package:sqlite3/sqlite3.dart' show Row;

import 'db.dart';

/// Memory row — subset of the `MemoryDB` wire shape both clients read
/// (desktop `GET /v3/memories`, `POST /v3/memories`; Siri recall).
class Memory {
  Memory({
    required this.id,
    required this.content,
    this.category = 'interesting',
    this.kind,
    this.createdAt,
    this.sourceConversationId,
    this.embedding,
  });

  factory Memory.fromJson(Map<String, dynamic> j) => Memory(
    id: j['id'] as String,
    content: j['content'] as String? ?? '',
    category: j['category'] as String? ?? 'interesting',
    kind: j['kind'] as String?,
    createdAt: j['created_at'] == null ? null : DateTime.tryParse(j['created_at'] as String),
    sourceConversationId: j['source_conversation_id'] as String?,
  );

  final String id;
  final String content;
  final String category;
  final String? kind;
  final DateTime? createdAt;
  final String? sourceConversationId;
  final List<double>? embedding;

  Map<String, dynamic> toWire() => {
    'id': id,
    'content': content,
    'category': category,
    if (kind != null) 'kind': kind,
    'created_at': (createdAt ?? DateTime.now()).toIso8601String(),
    // Recall results carry their source conversation so a hit can jump to
    // the moment it came from.
    if (sourceConversationId != null) 'source_conversation_id': sourceConversationId,
    'is_edited': false,
    'visibility': 'private',
  };
}

/// Action item — `ActionItemResponse` subset.
class ActionItem {
  ActionItem({
    required this.id,
    required this.description,
    this.completed = false,
    this.createdAt,
    this.completedAt,
    this.conversationId,
    this.dueAt,
    this.source,
  });

  factory ActionItem.fromJson(Map<String, dynamic> j) => ActionItem(
    id: j['id'] as String,
    description: j['description'] as String? ?? j['text'] as String? ?? '',
    completed: j['completed'] as bool? ?? false,
    createdAt: j['created_at'] == null ? null : DateTime.tryParse(j['created_at'] as String),
    completedAt: j['completed_at'] == null ? null : DateTime.tryParse(j['completed_at'] as String),
    conversationId: j['conversation_id'] as String?,
    dueAt: j['due_at'] == null ? null : DateTime.tryParse(j['due_at'] as String),
    source: j['source'] as String?,
  );

  final String id;
  final String description;
  final bool completed;
  final DateTime? createdAt;
  final DateTime? completedAt;
  final String? conversationId;
  final DateTime? dueAt;
  final String? source;

  Map<String, dynamic> toWire() => {
    'id': id,
    'description': description,
    'completed': completed,
    if (createdAt != null) 'created_at': createdAt!.toIso8601String(),
    if (completedAt != null) 'completed_at': completedAt!.toIso8601String(),
    if (conversationId != null) 'conversation_id': conversationId,
    if (dueAt != null) 'due_at': dueAt!.toIso8601String(),
    'status': completed ? 'completed' : 'pending',
  };
}

/// Persisted approximate-nearest-neighbour index over memory embeddings.
///
/// The host app supplies an implementation (ObjectBox HNSW on device); the
/// backend only depends on this shape, so `dart test` and standalone hosts
/// never load a native database library. Every method is best-effort: a throw
/// falls back to the exact cosine scan in [KnowledgeStore].
abstract interface class MemoryVectorIndex {
  /// Vector width this index was built for. Vectors of another width are not
  /// comparable and take the cosine path instead.
  int get dimensions;

  /// Indexed vector count; zero triggers a one-time rebuild from SQLite.
  int get count;

  void put(String memoryId, List<double> vector);

  void putAll(Map<String, List<double>> vectors);

  void remove(String memoryId);

  void clear();

  /// Nearest [limit] memory ids, closest first.
  List<String> search(List<double> query, int limit);

  void dispose();
}

/// Persistence for memories + action items over [LocalDb].
// Named params cannot be private fields in Dart; init list required.
// ignore_for_file: prefer_initializing_formals
class KnowledgeStore {
  KnowledgeStore(this._db, {MemoryVectorIndex? vectorIndex}) : _vectorIndex = vectorIndex;

  final LocalDb _db;

  /// Optional ANN accelerator. SQLite stays the source of truth; this only
  /// shortlists ids, which are then re-read from SQLite.
  final MemoryVectorIndex? _vectorIndex;

  // ---- memories ----
  void upsertMemory(Memory m) {
    _db.db.execute(
      'INSERT INTO memories (id, content, kind, source_conversation_id, created_at, embedding) '
      'VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET '
      'content=excluded.content, kind=excluded.kind',
      [
        m.id,
        m.content,
        m.category,
        m.sourceConversationId,
        (m.createdAt ?? DateTime.now()).toIso8601String(),
        m.embedding == null ? null : jsonEncode(m.embedding),
      ],
    );
    _syncVectors(m.id);
  }

  List<Memory> listMemories({int limit = 50, int offset = 0}) {
    final rows = _db.db.select('SELECT * FROM memories ORDER BY created_at DESC LIMIT ? OFFSET ?', [limit, offset]);
    return rows.map<Memory>(_memoryFromRow).toList();
  }

  Memory? getMemory(String id) {
    final rows = _db.db.select('SELECT * FROM memories WHERE id = ?', [id]);
    return rows.isEmpty ? null : _memoryFromRow(rows.first);
  }

  void deleteMemory(String id) {
    _db.db.execute('DELETE FROM memories WHERE id = ?', [id]);
    _db.db.execute('DELETE FROM memory_vectors WHERE memory_id = ?', [id]);
    _guardIndex(() => _vectorIndex?.remove(id));
  }

  void clearMemories() {
    _db.db.execute('DELETE FROM memories');
    _db.db.execute('DELETE FROM memory_vectors');
    _guardIndex(() => _vectorIndex?.clear());
  }

  /// Memories without a stored embedding, oldest first, for the host's
  /// one-time backfill once an embed engine is available.
  List<Memory> memoriesMissingEmbedding({int limit = 32}) {
    final rows = _db.db.select('SELECT * FROM memories WHERE embedding IS NULL ORDER BY created_at LIMIT ?', [limit]);
    return rows.map<Memory>(_memoryFromRow).toList();
  }

  /// Attaches an embedding to an existing memory without touching its content.
  /// [upsertMemory] deliberately keeps the old embedding on conflict, so the
  /// backfill needs this separate write.
  void setMemoryEmbedding(String id, List<double> embedding) {
    _db.db.execute('UPDATE memories SET embedding = ? WHERE id = ?', [jsonEncode(embedding), id]);
    _syncVectors(id);
  }

  List<Memory> searchMemories(String query, {int limit = 10}) {
    final like = '%$query%';
    final rows = _db.db.select('SELECT * FROM memories WHERE content LIKE ? ORDER BY created_at DESC LIMIT ?', [
      like,
      limit,
    ]);
    return rows.map<Memory>(_memoryFromRow).toList();
  }

  /// Cosine-ranked semantic search over stored embeddings. Memories without
  /// an embedding (created before the on-device embed engine was installed)
  /// are skipped. Null when no stored memory has a vector — callers then
  /// fall back to [searchMemories].
  ///
  /// Priority: the injected [MemoryVectorIndex] (ObjectBox HNSW on device)
  /// when its dimensions match the query; the sqlite-vector extension mirror
  /// when it is loaded on this connection; the exact Dart cosine scan
  /// otherwise. Every accelerator path is best-effort — any throw or
  /// dimension mismatch falls back to cosine, which stays authoritative.
  List<Memory>? searchMemoriesVector(List<double> queryVector, {int limit = 10}) {
    final query = _normalize(queryVector);
    if (query == null) return null;
    final hits = _indexSearch(query, limit);
    if (hits != null) return hits;
    if (_vectorReady) {
      final sqlHits = _vectorSearch(query, limit);
      if (sqlHits != null) return sqlHits;
    }
    return _cosineSearch(query, limit);
  }

  /// ANN path over the injected index. The index only shortlists ids; the
  /// rows are re-read from SQLite so it never becomes the source of truth.
  /// An empty index is rebuilt once from the JSON column. Null (not empty)
  /// means the path does not apply — wrong dimensions or a broken index —
  /// and the caller falls back.
  List<Memory>? _indexSearch(List<double> query, int limit) {
    final index = _vectorIndex;
    if (index == null) return null;
    try {
      if (index.dimensions != query.length) return null;
      if (index.count == 0) _rebuildIndex(index);
      final ids = index.search(query, limit);
      if (ids.isEmpty) return null;
      final rows = _db.db.select(
        'SELECT * FROM memories WHERE embedding IS NOT NULL AND id IN (${List.filled(ids.length, '?').join(',')})',
        ids,
      );
      // Keep the index's ranking; drop ids whose row vanished between the
      // shortlist and the read-back.
      final byId = {for (final r in rows) r['id'] as String: _memoryFromRow(r)};
      final found = [
        for (final id in ids)
          if (byId[id] != null) byId[id]!,
      ];
      return found.isEmpty ? null : found;
    } catch (_) {
      return null; // best-effort: the cosine path stays authoritative.
    }
  }

  /// One-time rebuild of a fresh index from the SQLite JSON column.
  void _rebuildIndex(MemoryVectorIndex index) {
    final rows = _db.db.select('SELECT id, embedding FROM memories WHERE embedding IS NOT NULL');
    final vectors = <String, List<double>>{};
    for (final r in rows) {
      final v = _decodeEmbedding(r['embedding'] as String?);
      final id = r['id'] as String;
      if (v == null || v.length != index.dimensions) continue;
      vectors[id] = v;
    }
    if (vectors.isNotEmpty) index.putAll(vectors);
  }

  /// Runs an index mutation guarded: every index method is best-effort, so a
  /// throw degrades to "the index is stale", never to a failed write.
  void _guardIndex(void Function() body) {
    try {
      body();
    } catch (_) {
      // Stale index rows only cost recall quality; cosine stays authoritative.
    }
  }

  /// Keeps the injected index in step with one memory row, read back from
  /// SQLite — the upsert's ON CONFLICT branch deliberately keeps the old
  /// embedding, so [Memory.embedding] is not the stored truth on update.
  /// A row whose embedding is missing or of another dimension leaves the
  /// index (dimensions mismatch ⇒ not comparable).
  void _syncVectors(String id) {
    _syncMirror(id);
    final index = _vectorIndex;
    if (index == null) return;
    final rows = _db.db.select('SELECT embedding FROM memories WHERE id = ?', [id]);
    final raw = rows.isEmpty ? null : rows.first['embedding'] as String?;
    final vector = _decodeEmbedding(raw);
    _guardIndex(() {
      if (vector == null || vector.length != index.dimensions) {
        index.remove(id);
      } else {
        index.put(id, vector);
      }
    });
  }

  /// Probes the connection once for `vector_as_f32`. A probe failure is
  /// permanent for this connection: every later call takes the Dart path.
  late final bool _vectorReady = _probeVector();

  bool _probeVector() {
    try {
      _db.db.select("SELECT vector_as_f32('[1.0]')");
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Dimension the mirror was last initialized for; a model swap (768→512)
  /// rebuilds the mirror from the JSON column.
  int? _vectorDim;

  void _ensureVectorIndex(int dim) {
    if (_vectorDim == dim) return;
    if (_vectorDim != null) {
      _db.db.execute('DELETE FROM memory_vectors');
    }
    _db.db.select("SELECT vector_init('memory_vectors', 'embedding', 'type=FLOAT32,dimension=$dim')");
    // Backfill memories stored before the extension loaded.
    _db.db.execute(
      'INSERT OR REPLACE INTO memory_vectors (memory_id, embedding) '
      'SELECT id, vector_as_f32(embedding) FROM memories '
      'WHERE embedding IS NOT NULL AND id NOT IN (SELECT memory_id FROM memory_vectors)',
    );
    _vectorDim = dim;
  }

  /// SQL nearest-neighbour via `vector_full_scan`. Null (not empty) means
  /// the extension path is unusable and the caller should fall back.
  List<Memory>? _vectorSearch(List<double> query, int limit) {
    try {
      _ensureVectorIndex(query.length);
      final rows = _db.db.select(
        'SELECT m.id, m.content, m.kind, m.source_conversation_id, m.created_at '
        "FROM vector_full_scan('memory_vectors', 'embedding', ?, ?) AS v "
        'JOIN memory_vectors mv ON mv.rowid = v.rowid '
        'JOIN memories m ON m.id = mv.memory_id',
        [jsonEncode(query), limit],
      );
      if (rows.isEmpty) return null;
      return rows.map<Memory>(_memoryFromProjection).toList();
    } catch (_) {
      return null;
    }
  }

  /// Keeps the F32 mirror in step with one memory row. Read-back from the
  /// row: the upsert's ON CONFLICT branch deliberately keeps the old
  /// embedding, so [m.embedding] is not the stored truth on update.
  void _syncMirror(String id) {
    if (!_vectorReady) return;
    final rows = _db.db.select('SELECT embedding FROM memories WHERE id = ?', [id]);
    final raw = rows.isEmpty ? null : rows.first['embedding'] as String?;
    if (raw == null || raw.isEmpty) {
      _db.db.execute('DELETE FROM memory_vectors WHERE memory_id = ?', [id]);
      return;
    }
    final dim = (_decodeEmbedding(raw) ?? const <double>[]).length;
    if (dim == 0) return;
    try {
      _ensureVectorIndex(dim);
      _db.db.execute('INSERT OR REPLACE INTO memory_vectors (memory_id, embedding) VALUES (?, vector_as_f32(?))', [
        id,
        raw,
      ]);
    } catch (_) {
      // Mirror is best-effort; the Dart cosine path stays authoritative.
    }
  }

  List<Memory>? _cosineSearch(List<double> query, int limit) {
    final rows = _db.db.select('SELECT * FROM memories WHERE embedding IS NOT NULL');
    if (rows.isEmpty) return null;
    final scored = <(double, Memory)>[];
    for (final r in rows) {
      final m = _memoryFromRow(r);
      final v = m.embedding;
      if (v == null || v.length != query.length) continue;
      final nv = _normalize(v);
      if (nv == null) continue;
      var dot = 0.0;
      for (var i = 0; i < nv.length; i++) {
        dot += nv[i] * query[i];
      }
      scored.add((dot, m));
    }
    if (scored.isEmpty) return null;
    scored.sort((a, b) => b.$1.compareTo(a.$1));
    return scored.take(limit).map((e) => e.$2).toList();
  }

  Memory _memoryFromProjection(Row r) => Memory(
    id: r['id'] as String,
    content: r['content'] as String,
    category: r['kind'] as String? ?? 'interesting',
    createdAt: r['created_at'] == null ? null : DateTime.tryParse(r['created_at'] as String),
    sourceConversationId: r['source_conversation_id'] as String?,
  );

  static List<double>? _normalize(List<double> v) {
    var norm = 0.0;
    for (final x in v) {
      norm += x * x;
    }
    if (norm <= 0) return null;
    final inv = 1.0 / sqrt(norm);
    return [for (final x in v) x * inv];
  }

  Memory _memoryFromRow(Row r) => Memory(
    id: r['id'] as String,
    content: r['content'] as String,
    category: r['kind'] as String? ?? 'interesting',
    createdAt: r['created_at'] == null ? null : DateTime.tryParse(r['created_at'] as String),
    sourceConversationId: r['source_conversation_id'] as String?,
    embedding: _decodeEmbedding(r['embedding'] as String?),
  );

  static List<double>? _decodeEmbedding(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return [for (final x in decoded) (x as num).toDouble()];
    } catch (_) {
      return null;
    }
  }

  // ---- action items ----
  void upsertActionItem(ActionItem a) {
    _db.db.execute(
      'INSERT INTO action_items (id, text, status, created_at, due_at, source, conversation_id) '
      'VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT(id) DO UPDATE SET '
      'text=excluded.text, status=excluded.status, due_at=excluded.due_at, '
      'conversation_id=excluded.conversation_id',
      [
        a.id,
        a.description,
        a.completed ? 'completed' : 'pending',
        (a.createdAt ?? DateTime.now()).toIso8601String(),
        a.dueAt?.toIso8601String(),
        a.source,
        a.conversationId,
      ],
    );
  }

  List<ActionItem> listActionItems({int limit = 50, int offset = 0}) {
    final rows = _db.db.select('SELECT * FROM action_items ORDER BY created_at DESC LIMIT ? OFFSET ?', [limit, offset]);
    return rows.map<ActionItem>(_actionItemFromRow).toList();
  }

  ActionItem? getActionItem(String id) {
    final rows = _db.db.select('SELECT * FROM action_items WHERE id = ?', [id]);
    return rows.isEmpty ? null : _actionItemFromRow(rows.first);
  }

  void deleteActionItem(String id) => _db.db.execute('DELETE FROM action_items WHERE id = ?', [id]);

  ActionItem _actionItemFromRow(Row r) => ActionItem(
    id: r['id'] as String,
    description: r['text'] as String,
    completed: (r['status'] as String? ?? 'pending') == 'completed',
    createdAt: r['created_at'] == null ? null : DateTime.tryParse(r['created_at'] as String),
    dueAt: r['due_at'] == null ? null : DateTime.tryParse(r['due_at'] as String),
    conversationId: r['conversation_id'] as String?,
    source: r['source'] as String?,
  );
}
