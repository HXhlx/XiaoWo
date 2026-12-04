import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Durable copies of chest-camera video segments.
///
/// The camera plugin records into the app cache; a clip is copied here before
/// that cache file is removed, so the recording survives the tick that made
/// it. Clips are removed by age, never by use.
class ChestClipStore {
  /// Matches the app's local audio retention default.
  static const retention = Duration(days: 30);

  static int _sequence = 0;

  static Future<Directory> _defaultDirectory() async {
    final documents = await getApplicationDocumentsDirectory();
    return Directory(p.join(documents.path, 'chest_clips'));
  }

  /// Copies [source] into the clip store and returns the durable file.
  /// The caller still owns [source]; a failed copy leaves it untouched.
  /// [conversationId], when the tick knows its live session, stamps the clip's
  /// name so stored video maps back to the conversation it was recorded in.
  static Future<File> retain(
    File source, {
    required DateTime capturedAt,
    String? conversationId,
    Directory? directory,
  }) async {
    final dir = directory ?? await _defaultDirectory();
    await dir.create(recursive: true);
    final extension = p.extension(source.path);
    final stamp = capturedAt.millisecondsSinceEpoch;
    final prefix = (conversationId == null || conversationId.isEmpty) ? 'chest_' : 'chest_${conversationId}_';
    while (true) {
      final target = File(p.join(dir.path, '$prefix$stamp' '_${_sequence++}$extension'));
      if (!await target.exists()) return source.copy(target.path);
    }
  }

  /// Deletes clips older than [retention]. Returns how many were removed.
  static Future<int> sweep({Directory? directory, DateTime? now}) async {
    final dir = directory ?? await _defaultDirectory();
    if (!await dir.exists()) return 0;
    final cutoff = (now ?? DateTime.now()).subtract(retention);
    var removed = 0;
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      if (await entity.lastModified().then((m) => m.isBefore(cutoff))) {
        try {
          await entity.delete();
          removed++;
        } on FileSystemException {
          // A clip held open by another reader stays until the next sweep.
        }
      }
    }
    return removed;
  }
}
