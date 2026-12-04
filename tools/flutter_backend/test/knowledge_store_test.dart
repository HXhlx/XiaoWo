import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/knowledge.dart';
import 'package:test/test.dart';

void main() {
  group('sqlite cosine path (no extension, no injected index)', () {
    late LocalDb db;
    late KnowledgeStore store;

    setUp(() async {
      db = LocalDb.inMemory();
      await db.migrate();
      store = KnowledgeStore(db);
    });

    tearDown(() => db.close());

    // The pure-Dart test host has no sqlite-vector extension loaded, so these
    // exercises pin the degraded path the embedded app falls back to when the
    // extension probe fails — the cosine ranking must stay authoritative.
    test('vector search ranks nearest memory first (cosine path)', () {
      store.upsertMemory(Memory(id: 'a', content: '爱吃火锅', embedding: [1.0, 0.0, 0.0]));
      store.upsertMemory(Memory(id: 'b', content: '养了猫', embedding: [0.0, 1.0, 0.0]));

      final hits = store.searchMemoriesVector([1.0, 0.1, 0.0], limit: 2);
      expect(hits, isNotNull);
      expect(hits!.map((m) => m.id).toList(), ['a', 'b']);
    });

    test('vector search skips memories without embeddings', () {
      store.upsertMemory(Memory(id: 'a', content: '无向量'));
      expect(store.searchMemoriesVector([1.0, 0.0, 0.0]), isNull);
    });

    test('dimension-mismatched memories never match', () {
      store.upsertMemory(Memory(id: 'a', content: '二维', embedding: [0.5, 0.5]));
      expect(store.searchMemoriesVector([1.0, 0.0, 0.0]), isNull);
    });

    test('upsert update branch keeps the old embedding (read-back mirror stays in step)', () {
      store.upsertMemory(Memory(id: 'a', content: '初版', embedding: [1.0, 0.0, 0.0]));
      // Re-upsert with a null embedding: ON CONFLICT keeps the stored vector.
      store.upsertMemory(Memory(id: 'a', content: '改标题'));
      final read = store.getMemory('a');
      expect(read!.embedding, isNotNull);

      final hits = store.searchMemoriesVector([1.0, 0.0, 0.0]);
      expect(hits, isNotNull);
      expect(hits!.single.id, 'a');
      expect(hits.single.content, '改标题');
    });

    test('delete and clear drop vector rows without touching the search path', () {
      store.upsertMemory(Memory(id: 'a', content: 'x', embedding: [1.0, 0.0, 0.0]));
      store.deleteMemory('a');
      expect(store.searchMemoriesVector([1.0, 0.0, 0.0]), isNull);

      store.upsertMemory(Memory(id: 'b', content: 'y', embedding: [0.0, 1.0, 0.0]));
      store.clearMemories();
      expect(store.listMemories(), isEmpty);
      expect(store.searchMemoriesVector([0.0, 1.0, 0.0]), isNull);
    });

    test('text search still matches substrings', () {
      store.upsertMemory(Memory(id: 'a', content: '用户养了一只猫叫团子'));
      expect(store.searchMemories('猫').single.id, 'a');
    });
  });

  group('injected MemoryVectorIndex (ObjectBox seam)', () {
    late LocalDb db;

    setUp(() async {
      db = LocalDb.inMemory();
      await db.migrate();
    });

    tearDown(() => db.close());

    test('an injected index shortlists and SQLite rows are read back', () {
      final index = _FakeIndex(3);
      final store = KnowledgeStore(db, vectorIndex: index);
      store.upsertMemory(Memory(id: 'a', content: '爱吃火锅', embedding: [1.0, 0.0, 0.0]));
      store.upsertMemory(Memory(id: 'b', content: '养了猫', embedding: [0.0, 1.0, 0.0]));

      final hits = store.searchMemoriesVector([1.0, 0.1, 0.0], limit: 2);
      expect(hits, isNotNull);
      expect(hits!.map((m) => m.id).toList(), ['a', 'b']);
      expect(index.rows.keys.toSet(), {'a', 'b'}, reason: 'upserts flowed into the index');
    });

    test('an empty index is rebuilt once from the SQLite JSON column', () {
      db.db.execute(
        "INSERT INTO memories (id, content, kind, source_conversation_id, created_at, embedding) "
        "VALUES ('a', '老记忆', 'interesting', NULL, '2026-01-01T00:00:00.000', '[1.0,0.0,0.0]'), "
        "('b', '老记忆二', 'interesting', NULL, '2026-01-01T00:00:00.000', '[0.5,0.5,0.0]')",
      );
      final index = _FakeIndex(3);
      final store = KnowledgeStore(db, vectorIndex: index);
      expect(index.rows, isEmpty, reason: 'not rebuilt before the first search');

      final hits = store.searchMemoriesVector([1.0, 0.0, 0.0], limit: 2);
      expect(hits, isNotNull);
      expect(hits!.first.id, 'a');
      expect(index.rows.keys.toSet(), {'a', 'b'}, reason: 'rebuild pulled both rows in');
    });

    test('a dimension-mismatched index falls back to cosine', () {
      final index = _FakeIndex(2); // 2-dim index vs 3-dim memories.
      final store = KnowledgeStore(db, vectorIndex: index);
      store.upsertMemory(Memory(id: 'a', content: '三维', embedding: [1.0, 0.0, 0.0]));

      final hits = store.searchMemoriesVector([1.0, 0.0, 0.0]);
      expect(hits, isNotNull, reason: 'cosine path stays authoritative');
      expect(hits!.single.id, 'a');
      expect(index.rows, isEmpty, reason: 'mismatched vectors never enter the index');
    });

    test('a broken index throws and the cosine path answers', () {
      final index = _FakeIndex(3, failSearch: true);
      final store = KnowledgeStore(db, vectorIndex: index);
      store.upsertMemory(Memory(id: 'a', content: '爱吃火锅', embedding: [1.0, 0.0, 0.0]));

      final hits = store.searchMemoriesVector([1.0, 0.0, 0.0]);
      expect(hits, isNotNull);
      expect(hits!.single.id, 'a');
    });

    test('delete and clear maintain the index through the guarded seam', () {
      final index = _FakeIndex(3);
      final store = KnowledgeStore(db, vectorIndex: index);
      store.upsertMemory(Memory(id: 'a', content: 'x', embedding: [1.0, 0.0, 0.0]));
      store.deleteMemory('a');
      expect(index.rows, isEmpty);

      store.upsertMemory(Memory(id: 'b', content: 'y', embedding: [0.0, 1.0, 0.0]));
      store.clearMemories();
      expect(index.rows, isEmpty);
    });
  });
}

/// The host-injected ANN index (ObjectBox HNSW on device) shortlists ids;
/// SQLite stays authoritative. These fakes pin the seam's contract.
class _FakeIndex implements MemoryVectorIndex {
  _FakeIndex(this._dim, {this.failSearch = false});

  final int _dim;
  final bool failSearch;
  final Map<String, List<double>> rows = {};

  @override
  int get dimensions => _dim;

  @override
  int get count => rows.length;

  @override
  void put(String memoryId, List<double> vector) => rows[memoryId] = List.of(vector);

  @override
  void putAll(Map<String, List<double>> vectors) => rows.addAll(vectors.map((k, v) => MapEntry(k, List.of(v))));

  @override
  void remove(String memoryId) => rows.remove(memoryId);

  @override
  void clear() => rows.clear();

  @override
  List<String> search(List<double> query, int limit) {
    if (failSearch) throw StateError('index exploded');
    final scored = <(double, String)>[];
    for (final e in rows.entries) {
      var dot = 0.0;
      for (var i = 0; i < _dim; i++) {
        dot += e.value[i] * query[i];
      }
      scored.add((dot, e.key));
    }
    scored.sort((a, b) => b.$1.compareTo(a.$1));
    return scored.take(limit).map((e) => e.$2).toList();
  }

  @override
  void dispose() {}
}
