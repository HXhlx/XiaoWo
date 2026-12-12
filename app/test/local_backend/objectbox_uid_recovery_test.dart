// Host-runnable (no ObjectBox native lib needed): this file must NOT import
// package:omi/objectbox.g.dart, which loads libobjectbox.so on open. It locks
// the D-B11 objectbox UID-recovery decision:
//
//   * only a UID-mismatch error may trigger the destructive recovery — a disk
//     or native-library error must never delete the store;
//   * the recovery deletes only the ObjectBox directory, never the sibling
//     `omi_local.db` that holds the conversations.
//
// The real delete+reopen path lives in openObjectBoxVectorIndex and needs the
// native lib, so it stays a device check; this file guards the predicate and
// the boundary the recovery depends on.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:omi/local_backend/objectbox_vector_index.dart';

void main() {
  test('isObjectBoxUidMismatch identifies the exact ObjectBox UID error', () {
    // The precise message an upgraded phone produced in B10/B11.
    final real = Exception(
      'failed to create store: Incoming entity ID 1:8285552296342182977 '
      'does not match existing UID 9010830684538406508',
    );
    expect(isObjectBoxUidMismatch(real), isTrue);
  });

  test('isObjectBoxUidMismatch rejects native-lib and disk errors', () {
    // Neither of these may ever delete a user's store.
    expect(
      isObjectBoxUidMismatch(
          Exception("Failed to load dynamic library 'libobjectbox.so': cannot open shared object file")),
      isFalse,
    );
    expect(isObjectBoxUidMismatch(const FileSystemException('No space left')), isFalse);
    expect(isObjectBoxUidMismatch(StateError('schema version too new')), isFalse);
  });

  test('recovery boundary: deleting the objectbox dir leaves omi_local.db intact', () {
    // Mirror the on-device layout: support/omi_local.db next to support/objectbox/.
    final support = Directory.systemTemp.createTempSync('obx_recovery_test');
    try {
      final db = File(p.join(support.path, 'omi_local.db'))..writeAsBytesSync([1, 2, 3, 4]);
      final objectbox = Directory(p.join(support.path, 'objectbox'))..createSync(recursive: true);
      File(p.join(objectbox.path, 'data.mdb')).writeAsBytesSync([9, 9, 9]);

      // The recovery's sole destructive step: remove only the vector store dir.
      objectbox.deleteSync(recursive: true);
      objectbox.createSync(recursive: true);

      expect(objectbox.existsSync(), isTrue);
      expect(File(p.join(objectbox.path, 'data.mdb')).existsSync(), isFalse, reason: 'stale HNSW rows must be gone');
      expect(db.existsSync(), isTrue, reason: 'the conversation DB must survive');
      expect(db.readAsBytesSync(), [1, 2, 3, 4]);
    } finally {
      support.deleteSync(recursive: true);
    }
  });
}
