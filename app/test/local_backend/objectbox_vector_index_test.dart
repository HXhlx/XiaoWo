// Runs under `flutter test` (objectbox needs the native library, which the
// Flutter tool provides on a device/desktop run; see the note under
// openObjectBoxVectorIndex if it cannot be loaded).
//
// The HNSW index is compiled at a fixed 768 dims (the @HnswIndex annotation is
// a compile-time constant), so the fixture vectors are 768-long even though
// the test only exercises 3 meaningful axes.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:omi/local_backend/objectbox_vector_index.dart';
import 'package:omi/objectbox.g.dart';

List<double> _basis(int axis, {double weight = 1.0}) {
  final v = List<double>.filled(768, 0);
  v[axis] = weight;
  return v;
}

void main() {
  late Directory temp;
  Store? store;
  late ObjectBoxVectorIndex index;

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('obx_vector_index_test');
    store = await openStore(directory: temp.path);
    index = ObjectBoxVectorIndex(store!, dimensions: 768);
  });

  tearDown(() {
    store?.close();
    store = null;
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  test('nearest neighbor ranks the matching axis first', () {
    index.putAll({'a': _basis(0), 'b': _basis(1)});
    expect(index.count, 2);

    final hits = index.search([..._basis(0, weight: 1.0)]..[1] = 0.1, 2);
    expect(hits.first, 'a');
  });

  test('put with the same id upserts instead of adding a row', () {
    index.put('a', _basis(0));
    index.put('a', _basis(1));
    expect(index.count, 1);
    expect(index.search(_basis(1), 1).first, 'a');
  });

  test('remove and clear', () {
    index.putAll({'a': _basis(0), 'b': _basis(1)});
    index.remove('a');
    expect(index.count, 1);
    index.clear();
    expect(index.count, 0);
  });

  test('reopening the same directory keeps the vectors', () async {
    index.put('a', _basis(0));
    store!.close();
    store = null;

    store = await openStore(directory: temp.path);
    index = ObjectBoxVectorIndex(store!, dimensions: 768);
    expect(index.count, 1);
    expect(index.search(_basis(0), 1).first, 'a');
  });
}
