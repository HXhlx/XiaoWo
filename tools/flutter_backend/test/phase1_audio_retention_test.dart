import 'dart:typed_data';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/store.dart';
import 'package:test/test.dart';

/// Phase-one kept-audio retention: `conversation_audio` rows past the 30-day
/// window are swept, fresher rows survive, and a surviving capture still
/// offers the non-empty `audio_files` playback entry. The sweep mechanism is
/// exercised generically in diarization_test.dart; this file pins the 30-day
/// constant and the playback wire after a sweep.
void main() {
  late LocalDb db;
  late ConversationStore store;

  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
    store = ConversationStore(db);
  });

  tearDown(() => db.close());

  /// Appends one 1s PCM16/8 kHz row, then back-dates it so the sweep has a
  /// real age to cut on (`appendConversationAudio` always stamps "now").
  void appendAt(String conversationId, DateTime createdAt) {
    store.appendConversationAudio(conversationId, Uint8List(16000), sampleRate: 8000);
    db.db.execute('UPDATE conversation_audio SET created_at = ? WHERE conversation_id = ?', [
      createdAt.toIso8601String(),
      conversationId,
    ]);
  }

  test('sweep drops captures older than 30 days and keeps the rest', () {
    final now = DateTime.now();
    appendAt('expired', now.subtract(const Duration(days: 31)));
    appendAt('kept', now.subtract(const Duration(days: 29)));

    final removed = store.sweepConversationAudio(ConversationStore.conversationAudioRetention);

    expect(removed, 1, reason: 'exactly the 31-day-old row is past the window');
    expect(store.hasConversationAudio('expired'), isFalse);
    expect(store.hasConversationAudio('kept'), isTrue);
  });

  test('a retained capture still yields a non-empty audio_files entry', () {
    final now = DateTime.now();
    appendAt('kept', now.subtract(const Duration(days: 29)));

    store.sweepConversationAudio(ConversationStore.conversationAudioRetention);

    final wire = store.conversationAudioWire('kept', now.subtract(const Duration(days: 29)));
    expect(wire, isNotNull);
    final file = wire!.audioFile;
    expect(file, isNotEmpty, reason: 'audio_files must turn the player on');
    expect(file['id'], 'local-kept');
    expect(file['duration'], closeTo(1, 0.001));
    expect(wire.conversationAudio['spans'] as List, isNotEmpty);
  });
}
