import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/knowledge.dart';
import 'package:test/test.dart';

void main() {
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
    store.upsertMemory(Memory(
        id: 'a',
        content: '爱吃火锅',
        embedding: [1.0, 0.0, 0.0]));
    store.upsertMemory(Memory(
        id: 'b',
        content: '养了猫',
        embedding: [0.0, 1.0, 0.0]));

    final hits = store.searchMemoriesVector([1.0, 0.1, 0.0], limit: 2);
    expect(hits, isNotNull);
    expect(hits!.map((m) => m.id).toList(), ['a', 'b']);
  });

  test('vector search skips memories without embeddings', () {
    store.upsertMemory(Memory(id: 'a', content: '无向量'));
    expect(store.searchMemoriesVector([1.0, 0.0, 0.0]), isNull);
  });

  test('dimension-mismatched memories never match', () {
    store.upsertMemory(Memory(
        id: 'a', content: '二维', embedding: [0.5, 0.5]));
    expect(store.searchMemoriesVector([1.0, 0.0, 0.0]), isNull);
  });

  test('upsert update branch keeps the old embedding (read-back mirror stays in step)', () {
    store.upsertMemory(Memory(
        id: 'a',
        content: '初版',
        embedding: [1.0, 0.0, 0.0]));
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
    store.upsertMemory(Memory(
        id: 'a', content: 'x', embedding: [1.0, 0.0, 0.0]));
    store.deleteMemory('a');
    expect(store.searchMemoriesVector([1.0, 0.0, 0.0]), isNull);

    store.upsertMemory(Memory(
        id: 'b', content: 'y', embedding: [0.0, 1.0, 0.0]));
    store.clearMemories();
    expect(store.listMemories(), isEmpty);
    expect(store.searchMemoriesVector([0.0, 1.0, 0.0]), isNull);
  });

  test('text search still matches substrings', () {
    store.upsertMemory(Memory(id: 'a', content: '用户养了一只猫叫团子'));
    expect(store.searchMemories('猫').single.id, 'a');
  });
}
