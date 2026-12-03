import 'dart:convert';
import 'dart:typed_data';

import 'conversation.dart';
import 'db.dart';

/// Conversation persistence over [LocalDb]. Wire keys map to columns; the
/// `structured` column stays opaque JSON (notes/action-item payload).
class ConversationStore {
  ConversationStore(this._db);

  final LocalDb _db;

  void upsert(Conversation c) {
    _db.db.execute(
      'INSERT INTO conversations (id, started_at, finished_at, status, source, '
      'language, title, visibility, structured, discarded) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET started_at=excluded.started_at, '
      'finished_at=excluded.finished_at, status=excluded.status, '
      'source=excluded.source, language=excluded.language, title=excluded.title, '
      'visibility=excluded.visibility, structured=excluded.structured, '
      'discarded=excluded.discarded',
      [
        c.id,
        c.startedAt.toIso8601String(),
        c.finishedAt?.toIso8601String(),
        c.status,
        c.source,
        c.language,
        c.title,
        c.visibility,
        null,
        c.discarded ? 1 : 0,
      ],
    );
  }

  void replaceSegments(String conversationId, List<TranscriptSegment> segs) {
    _db.db.execute(
      'DELETE FROM transcript_segments WHERE conversation_id = ?',
      [conversationId],
    );
    for (final s in segs) {
      _db.db.execute(
        'INSERT INTO transcript_segments (conversation_id, text, start, end, speaker) '
        'VALUES (?, ?, ?, ?, ?)',
        [conversationId, s.text, s.start, s.end, s.speaker],
      );
    }
  }

  /// Rewrites `transcript_segments.speaker` for [conversationId] from a
  /// list aligned with [segments] (start order). Shorter lists label the
  /// leading segments only; no schema change — the column already exists.
  void applySpeakerLabels(String conversationId, List<String> speakers) {
    final rows = _db.db.select(
      'SELECT id FROM transcript_segments WHERE conversation_id = ? ORDER BY start ASC',
      [conversationId],
    );
    final n = rows.length < speakers.length ? rows.length : speakers.length;
    for (var i = 0; i < n; i++) {
      _db.db.execute(
        'UPDATE transcript_segments SET speaker = ? WHERE id = ?',
        [speakers[i], rows[i]['id']],
      );
    }
  }

  List<TranscriptSegment> segments(String conversationId) {
    final rows = _db.db.select(
      'SELECT text, start, end, speaker FROM transcript_segments '
      'WHERE conversation_id = ? ORDER BY start ASC',
      [conversationId],
    );
    return rows
        .map((r) => TranscriptSegment(
              text: r['text'] as String,
              isUser: _isUserSpeaker(r['speaker'] as String?),
              start: (r['start'] as num).toDouble(),
              end: (r['end'] as num).toDouble(),
              speaker: r['speaker'] as String? ?? 'SPEAKER_00',
            ))
        .toList();
  }

  /// Omi encodes the user's own speech as speaker `SPEAKER_00` by default and
  /// flags it with `is_user`; the local build keeps that convention.
  static bool _isUserSpeaker(String? speaker) => speaker == null || speaker == 'SPEAKER_00';

  Conversation? get(String id) {
    final rows = _db.db.select('SELECT * FROM conversations WHERE id = ?', [id]);
    if (rows.isEmpty) return null;
    final r = rows.first;
    return Conversation(
      id: r['id'] as String,
      startedAt: DateTime.parse(r['started_at'] as String),
      finishedAt: r['finished_at'] == null
          ? null
          : DateTime.parse(r['finished_at'] as String),
      status: r['status'] as String? ?? 'processing',
      source: r['source'] as String? ?? 'desktop',
      language: r['language'] as String? ?? 'zh',
      title: r['title'] as String?,
      visibility: r['visibility'] as String? ?? 'private',
      discarded: (r['discarded'] as int? ?? 0) == 1,
      transcript: segments(id),
      photos: photosOf(id),
    );
  }

  List<Conversation> list({int limit = 50, int offset = 0}) {
    final rows = _db.db.select(
      'SELECT * FROM conversations ORDER BY started_at DESC LIMIT ? OFFSET ?',
      [limit, offset],
    );
    return rows.map((r) {
      final c = Conversation(
        id: r['id'] as String,
        startedAt: DateTime.parse(r['started_at'] as String),
        finishedAt: r['finished_at'] == null
            ? null
            : DateTime.parse(r['finished_at'] as String),
        status: r['status'] as String? ?? 'processing',
        source: r['source'] as String? ?? 'desktop',
        language: r['language'] as String? ?? 'zh',
        title: r['title'] as String?,
        visibility: r['visibility'] as String? ?? 'private',
        discarded: (r['discarded'] as int? ?? 0) == 1,
      );
      return c;
    }).toList();
  }

  int count() => _db.db.select('SELECT COUNT(*) AS n FROM conversations').first['n'] as int;

  void delete(String id, {bool cascade = false}) {
    _db.db.execute('DELETE FROM conversations WHERE id = ?', [id]);
    _db.db.execute('DELETE FROM transcript_segments WHERE conversation_id = ?', [id]);
    _db.db.execute('DELETE FROM conversation_audio WHERE conversation_id = ?', [id]);
    _db.db.execute('DELETE FROM settings WHERE key = ?', [_photosKey(id)]);
    if (cascade) {
      _db.db.execute('DELETE FROM action_items WHERE conversation_id = ?', [id]);
    }
  }

  // ---- glasses / chest-camera photos ----

  static String _photosKey(String id) => 'photos:$id';

  List<Map<String, Object?>> photosOf(String conversationId) {
    final raw = _db.getSetting(_photosKey(conversationId));
    if (raw == null || raw.isEmpty) return [];
    final decoded = jsonDecode(raw);
    if (decoded is! List) return [];
    return [
      for (final item in decoded)
        if (item is Map) Map<String, Object?>.from(item),
    ];
  }

  // shortcut: stores the full JPEG base64, upgrade when a chest session runs for hours
  void appendPhoto(String conversationId, Map<String, Object?> photo) {
    final next = photosOf(conversationId)..add(photo);
    _db.setSetting(_photosKey(conversationId), jsonEncode(next));
  }

  void rekeyPhotos(String from, String to) {
    if (from == to) return;
    final moved = photosOf(from);
    if (moved.isEmpty) return;
    final dest = photosOf(to)..addAll(moved);
    _db.setSetting(_photosKey(to), jsonEncode(dest));
    _db.db.execute('DELETE FROM settings WHERE key = ?', [_photosKey(from)]);
  }

  // ---- conversation audio (diarization + retained capture) ----

  /// How long a kept capture outlives its finalize. Mirrors the app's
  /// 30-day local audio retention; deletion is by age, never by use.
  static const conversationAudioRetention = Duration(days: 30);

  /// Appends one PCM16 chunk of a live capture. Rows accumulate in arrival
  /// order; [conversationAudio] concatenates them by `id`.
  void appendConversationAudio(String conversationId, Uint8List pcm, {int sampleRate = 16000}) {
    _db.db.execute(
      'INSERT INTO conversation_audio (conversation_id, pcm, sample_rate, created_at) '
      'VALUES (?, ?, ?, ?)',
      [conversationId, pcm, sampleRate, DateTime.now().toIso8601String()],
    );
  }

  /// The whole capture stored for [conversationId], or null when no audio
  /// was kept (diarization off, desktop `from-segments`, already expired).
  ({Uint8List pcm, int sampleRate})? conversationAudio(String conversationId) {
    final rows = _db.db.select(
      'SELECT pcm, sample_rate FROM conversation_audio WHERE conversation_id = ? ORDER BY id ASC',
      [conversationId],
    );
    if (rows.isEmpty) return null;
    final builder = BytesBuilder(copy: false);
    var sampleRate = 16000;
    for (final r in rows) {
      builder.add(r['pcm'] as Uint8List);
      sampleRate = r['sample_rate'] as int? ?? sampleRate;
    }
    return (pcm: builder.takeBytes(), sampleRate: sampleRate);
  }

  /// Moves the kept audio when the client id arrives after audio already
  /// landed under the server-minted placeholder.
  void rekeyConversationAudio(String from, String to) {
    if (from == to) return;
    _db.db.execute(
      'UPDATE conversation_audio SET conversation_id = ? WHERE conversation_id = ?',
      [to, from],
    );
  }

  void clearConversationAudio(String conversationId) => _db.db.execute(
        'DELETE FROM conversation_audio WHERE conversation_id = ?',
        [conversationId],
      );

  /// Drops kept audio past the retention age. Returns the number of rows
  /// removed.
  int sweepConversationAudio(Duration maxAge) {
    final cutoff = DateTime.now().subtract(maxAge).toIso8601String();
    _db.db.execute('DELETE FROM conversation_audio WHERE created_at < ?', [cutoff]);
    return _db.db.updatedRows;
  }

  /// Serialise a conversation with its transcript for API responses.
  Map<String, dynamic> toWire(String id) {
    final c = get(id);
    if (c == null) throw StateError('missing conversation $id');
    return c.toJson();
  }

  /// JSON body form used in `structured`-driven notes; kept for the pipeline
  /// step, which writes notes back into this column.
  void setStructured(String id, Object payload) {
    _db.db.execute(
      'UPDATE conversations SET structured = ? WHERE id = ?',
      [jsonEncode(payload), id],
    );
  }
}