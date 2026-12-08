import 'dart:typed_data';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/store.dart';
import 'package:test/test.dart';

/// Phase-one kept-audio retention: one user setting decides the window (owner
/// decision 2026-12-08). 7 days by default, 1–30 selectable, 30 the ceiling;
/// `conversation_audio` rows past it are swept, fresher rows survive, and a
/// surviving capture still offers the non-empty `audio_files` playback entry.
/// The sweep mechanism is exercised generically in diarization_test.dart; this
/// file pins the default, the per-setting window and the clamp.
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

  test('with no setting at all the window is 7 days', () {
    expect(store.audioRetentionDays, ConversationStore.defaultAudioRetentionDays);
    expect(store.conversationAudioRetention, const Duration(days: 7));
  });

  test('the sweep follows the setting: 3 days drops a 4-day-old row and keeps a 2-day-old one', () {
    store.setAudioRetentionDays(3);
    final now = DateTime.now();
    appendAt('expired', now.subtract(const Duration(days: 4)));
    appendAt('kept', now.subtract(const Duration(days: 2)));

    final removed = store.sweepConversationAudioNow();

    expect(removed, 1, reason: 'exactly the 4-day-old row is past a 3-day window');
    expect(store.hasConversationAudio('expired'), isFalse);
    expect(store.hasConversationAudio('kept'), isTrue);
  });

  test('a value over 30 clamps to the 30-day ceiling', () {
    store.setAudioRetentionDays(90);
    expect(store.audioRetentionDays, 30);

    final now = DateTime.now();
    appendAt('inside', now.subtract(const Duration(days: 29)));
    appendAt('past', now.subtract(const Duration(days: 31)));
    final removed = store.sweepConversationAudioNow();

    expect(removed, 1, reason: '29 days stays under the clamped 30-day window, 31 does not');
    expect(store.hasConversationAudio('inside'), isTrue);
    expect(store.hasConversationAudio('past'), isFalse);
  });

  test('a value under 1 clamps to 1 day', () {
    store.setAudioRetentionDays(0);
    expect(store.audioRetentionDays, 1);
  });

  test('a retained capture still yields a non-empty audio_files entry', () {
    store.setAudioRetentionDays(7);
    final now = DateTime.now();
    appendAt('kept', now.subtract(const Duration(days: 2)));

    store.sweepConversationAudioNow();

    final wire = store.conversationAudioWire('kept', now.subtract(const Duration(days: 2)));
    expect(wire, isNotNull);
    final file = wire!.audioFile;
    expect(file, isNotEmpty, reason: 'audio_files must turn the player on');
    expect(file['id'], 'local-kept');
    expect(file['duration'], closeTo(1, 0.001));
    expect(wire.conversationAudio['spans'] as List, isNotEmpty);
  });
}
