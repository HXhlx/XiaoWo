import 'package:objectbox/objectbox.dart';

/// Persisted row backing the ObjectBox HNSW vector index.
///
/// `memoryId` is the SQLite memory id (`memories.id`), keyed uniquely so a
/// re-put upserts instead of duplicating. `vector` carries the bge-base-zh
/// embedding; the HNSW index is fixed at 768 dims (the annotation must be a
/// compile-time constant, so the [MemoryVectorIndex.dimensions] claim is a
/// separate runtime notion the backend uses to decide comparability).
///
/// Imported by generated `objectbox.g.dart`, so it must not import that file
/// (a fresh tree has no generated file for it to resolve, and the generator
/// would deadlock on the cycle).
@Entity()
class MemoryVectorEntity {
  @Id()
  int id = 0;

  @Unique(onConflict: ConflictStrategy.replace)
  String memoryId = '';

  @HnswIndex(dimensions: 768, distanceType: VectorDistanceType.dotProduct)
  @Property(type: PropertyType.floatVector)
  List<double>? vector;

  MemoryVectorEntity(this.memoryId, this.vector);
}
