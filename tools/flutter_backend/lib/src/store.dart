import 'dart:convert';
import 'dart:io' show File;
import 'dart:typed_data';

import 'conversation.dart';
import 'conversation_merge.dart' show MergeCandidate;
import 'db.dart';
import 'kept_audio.dart';
import 'sync_local_files.dart' show parseWalFrames, decodeWalFramesToPcm, defaultOpusFrameDecoderFactory;

/// Conversation persistence over [LocalDb]. Wire keys map to columns; the
/// `structured` column stays opaque JSON (notes/action-item payload).
class ConversationStore {
  ConversationStore(this._db);

  final LocalDb _db;

  /// The underlying store, for sibling services that share one SQLite file
  /// (semantic index, voiceprints).
  LocalDb get db => _db;

  /// App card catalog, seeded by `Api` at startup. Drives the wire
  /// `suggested_summarization_apps` list and the pipeline's app runs.
  List<Map<String, dynamic>> appCatalog = const [];

  void upsert(Conversation c) {
    _db.db.execute(
      'INSERT INTO conversations (id, started_at, finished_at, status, source, '
      'language, title, visibility, structured, discarded, geolocation) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET started_at=excluded.started_at, '
      'finished_at=excluded.finished_at, status=excluded.status, '
      'source=excluded.source, language=excluded.language, title=excluded.title, '
      'visibility=excluded.visibility, structured=excluded.structured, '
      'discarded=excluded.discarded, '
      // D-B10-1: a later recording that joins this conversation may carry no
      // place of its own (e.g. a WAL without a location). Keep the row's
      // existing place instead of clobbering it with null. Every caller that
      // rebuilds an existing row still passes its place explicitly; this is the
      // last-resort guard so no upsert ever wipes a stored place by omission.
      'geolocation=COALESCE(excluded.geolocation, geolocation)',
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
        c.geolocation == null ? null : jsonEncode(c.geolocation),
      ],
    );
  }

  void replaceSegments(String conversationId, List<TranscriptSegment> segs) {
    _db.db.execute('DELETE FROM transcript_segments WHERE conversation_id = ?', [conversationId]);
    for (final s in segs) {
      _insertSegment(conversationId, s);
    }
  }

  void _insertSegment(String conversationId, TranscriptSegment s) {
    _db.db.execute(
      'INSERT INTO transcript_segments (conversation_id, text, start, end, speaker, person_id, is_user, speaker_id_scope, speaker_label_source) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        conversationId,
        s.text,
        s.start,
        s.end,
        s.speaker,
        s.personId,
        s.isUser ? 1 : 0,
        s.speakerIdScope,
        s.speakerLabelSource,
      ],
    );
  }

  /// Rewrites `transcript_segments.speaker` for [conversationId] from a
  /// list aligned with [segments] (start order). Shorter lists label the
  /// leading segments only; no schema change — the column already exists.
  void applySpeakerLabels(String conversationId, List<String> speakers) {
    final rows = _db.db.select('SELECT id FROM transcript_segments WHERE conversation_id = ? ORDER BY start ASC', [
      conversationId,
    ]);
    final n = rows.length < speakers.length ? rows.length : speakers.length;
    for (var i = 0; i < n; i++) {
      _db.db.execute('UPDATE transcript_segments SET speaker = ? WHERE id = ?', [speakers[i], rows[i]['id']]);
    }
  }

  List<TranscriptSegment> segments(String conversationId) {
    final rows = _db.db.select(
      'SELECT id, text, start, end, speaker, person_id, is_user, speaker_id_scope, speaker_label_source '
      'FROM transcript_segments WHERE conversation_id = ? ORDER BY start ASC',
      [conversationId],
    );
    return rows
        .map(
          (r) => TranscriptSegment(
            id: '${r['id'] as int}',
            text: r['text'] as String,
            // The is_user column is authoritative; the `SPEAKER_00 == owner`
            // convention only fills in rows written before the column existed
            // (is_user NULL), so a phone mic that marks everyone SPEAKER_00
            // is no longer wrongly read back as the owner (D-B7b-1).
            isUser: r['is_user'] == null ? _isUserSpeaker(r['speaker'] as String?) : (r['is_user'] as int? ?? 0) == 1,
            start: (r['start'] as num).toDouble(),
            end: (r['end'] as num).toDouble(),
            speaker: r['speaker'] as String? ?? 'SPEAKER_00',
            personId: r['person_id'] as String?,
            speakerIdScope: r['speaker_id_scope'] as String?,
            speakerLabelSource: r['speaker_label_source'] as String?,
          ),
        )
        .toList();
  }

  /// 小蜗 encodes the user's own speech as speaker `SPEAKER_00` by default and
  /// flags it with `is_user`; the local build keeps that convention.
  static bool _isUserSpeaker(String? speaker) => speaker == null || speaker == 'SPEAKER_00';

  Conversation? get(String id) {
    final rows = _db.db.select('SELECT * FROM conversations WHERE id = ?', [id]);
    if (rows.isEmpty) return null;
    final r = rows.first;
    final startedAt = DateTime.parse(r['started_at'] as String);
    final audioWire = conversationAudioWire(id, startedAt);
    final structuredRaw = r['structured'] as String?;
    Map<String, dynamic>? structured;
    if (structuredRaw != null && structuredRaw.isNotEmpty) {
      final decoded = jsonDecode(structuredRaw);
      if (decoded is Map<String, dynamic>) structured = decoded;
    }
    final transcript = segments(id);
    return Conversation(
      id: r['id'] as String,
      startedAt: startedAt,
      finishedAt: r['finished_at'] == null ? null : DateTime.parse(r['finished_at'] as String),
      status: r['status'] as String? ?? 'processing',
      source: r['source'] as String? ?? 'desktop',
      language: r['language'] as String? ?? 'zh',
      title: r['title'] as String?,
      visibility: r['visibility'] as String? ?? 'private',
      discarded: (r['discarded'] as int? ?? 0) == 1,
      transcript: transcript,
      photos: photosOf(id),
      audioFile: audioWire?.audioFile,
      conversationAudio: audioWire?.conversationAudio,
      structured: structured,
      appResults: _appResultsFrom(structured),
      suggestedSummarizationApps: _suggestedSummarizationApps(),
      homeStep: _homeStep(r['status'] as String?, transcript.isNotEmpty),
      geolocation: _geolocationOf(r['geolocation'] as String?),
    );
  }

  /// Decodes the stored place, mapping `Geolocation.toJson()` back for the
  /// wire (client `ServerConversation.geolocation`). Null for older rows.
  static Map<String, dynamic>? _geolocationOf(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  /// `home_step` for a completed conversation that owns a transcript: this
  /// backend runs no home pipeline after the transcript lands, so the client
  /// must not read a title-less row (notes still pending, or no LLM card) as
  /// still transcribing. Anything else leaves the key off the wire.
  static String? _homeStep(String? status, bool hasTranscript) =>
      status == 'completed' && hasTranscript ? 'ready' : null;

  /// The `structured.apps_results` entries projected onto the wire field.
  /// Null (no key) keeps the current empty-list default.
  static List<Map<String, dynamic>>? _appResultsFrom(Map<String, dynamic>? structured) {
    final raw = structured?['apps_results'];
    if (raw is! List) return null;
    return [
      for (final item in raw)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  /// Ids of catalog apps that process a conversation — the apps the detail
  /// page offers to re-run. Empty when the catalog is unseeded.
  List<String> _suggestedSummarizationApps() => [
    for (final a in appCatalog)
      if (a['capabilities'] is List && (a['capabilities'] as List).contains('conversation_processing'))
        a['id'] as String,
  ];

  List<Conversation> list({int limit = 50, int offset = 0}) {
    // Segment count rides along so a list read (which omits transcripts)
    // can still stamp `home_step` without a second query per row.
    final rows = _db.db.select(
      'SELECT c.*, (SELECT COUNT(*) FROM transcript_segments ts WHERE ts.conversation_id = c.id) AS segment_count '
      'FROM conversations c ORDER BY c.started_at DESC LIMIT ? OFFSET ?',
      [limit, offset],
    );
    return rows.map((r) {
      final c = Conversation(
        id: r['id'] as String,
        startedAt: DateTime.parse(r['started_at'] as String),
        finishedAt: r['finished_at'] == null ? null : DateTime.parse(r['finished_at'] as String),
        status: r['status'] as String? ?? 'processing',
        source: r['source'] as String? ?? 'desktop',
        language: r['language'] as String? ?? 'zh',
        title: r['title'] as String?,
        visibility: r['visibility'] as String? ?? 'private',
        discarded: (r['discarded'] as int? ?? 0) == 1,
        homeStep: _homeStep(r['status'] as String?, (r['segment_count'] as int? ?? 0) > 0),
        geolocation: _geolocationOf(r['geolocation'] as String?),
      );
      return c;
    }).toList();
  }

  int count() => _db.db.select('SELECT COUNT(*) AS n FROM conversations').first['n'] as int;

  /// Conversations whose bounds could absorb a recording of [start]..[end]
  /// under a merge window: rows whose `finished_at >= start - window` and whose
  /// `started_at <= end + window`. The [MergeCandidate] shape keeps the merge
  /// rule (`selectMergeTarget`) independent of the wire model (D-B7-6).
  List<MergeCandidate> mergeCandidates(DateTime start, DateTime end, {Duration window = const Duration(seconds: 120)}) {
    final rows = _db.db.select(
      'SELECT * FROM conversations WHERE (finished_at IS NULL OR finished_at >= ?) AND started_at <= ? '
      'ORDER BY started_at DESC',
      [start.subtract(window).toIso8601String(), end.add(window).toIso8601String()],
    );
    return [
      for (final r in rows)
        MergeCandidate(
          id: r['id'] as String,
          startedAt: DateTime.parse(r['started_at'] as String),
          finishedAt: r['finished_at'] == null ? null : DateTime.parse(r['finished_at'] as String),
          deleted: (r['discarded'] as int? ?? 0) == 1,
        ),
    ];
  }

  // ---- speaker assignment ----

  /// Applies a bulk speaker assignment to [segmentIds] of [conversationId].
  /// [assignType] is `is_user` (owner) or `person_id` ([value] is the person
  /// id, or null to clear). Rows already carrying a manual label are still
  /// rewritten — the user's latest decision wins. Returns how many rows changed.
  /// Segments not in [segmentIds] keep their labels.
  int applyBulk(String conversationId, List<String> segmentIds, {required String assignType, String? value}) {
    final ids = <int>{};
    for (final raw in segmentIds) {
      final n = int.tryParse(raw);
      if (n != null) ids.add(n);
    }
    if (ids.isEmpty) return 0;
    final marks = List.filled(ids.length, '?').join(',');
    final args = ids.toList();
    switch (assignType) {
      case 'is_user':
        _db.db.execute(
          'UPDATE transcript_segments SET is_user = 1, person_id = NULL, speaker_label_source = ? '
          'WHERE conversation_id = ? AND id IN ($marks)',
          ['manual', conversationId, ...args],
        );
      case 'person_id':
        _db.db.execute(
          'UPDATE transcript_segments SET is_user = 0, person_id = ?, speaker_label_source = ? '
          'WHERE conversation_id = ? AND id IN ($marks)',
          [value, 'manual', conversationId, ...args],
        );
      case 'not_a_person':
        _db.db.execute(
          'UPDATE transcript_segments SET is_user = 0, person_id = NULL, speaker_label_source = ? '
          'WHERE conversation_id = ? AND id IN ($marks)',
          ['manual', conversationId, ...args],
        );
      default:
        return 0;
    }
    return _db.db.updatedRows;
  }

  /// Rewrites every segment the user named with a voice in [conversationId]
  /// (the "apply to the whole voice" path). Matches on the capture speaker
  /// label; returns rows changed.
  int applyBySpeakerLabel(String conversationId, {required String speaker, required String assignType, String? value}) {
    if (speaker.isEmpty) return 0;
    final personId = assignType == 'person_id' ? value : null;
    final isUser = assignType == 'is_user' ? 1 : 0;
    _db.db.execute(
      'UPDATE transcript_segments SET is_user = ?, person_id = ?, speaker_label_source = ? '
      'WHERE conversation_id = ? AND speaker = ?',
      [isUser, personId, 'manual', conversationId, speaker],
    );
    return _db.db.updatedRows;
  }

  /// Applies an automatic (voiceprint) label to segments the user has not
  /// already decided. Returns rows changed. `source` is `auto` for a confident
  /// match or `carried` for an unconfirmed near-match.
  int applyAutoLabel(
    String conversationId,
    List<String> segmentIds, {
    required String personId,
    required bool isUser,
    required String source,
  }) {
    final ids = <int>{};
    for (final raw in segmentIds) {
      final n = int.tryParse(raw);
      if (n != null) ids.add(n);
    }
    if (ids.isEmpty) return 0;
    final marks = List.filled(ids.length, '?').join(',');
    _db.db.execute(
      'UPDATE transcript_segments SET is_user = ?, person_id = ?, speaker_label_source = ? '
      'WHERE conversation_id = ? AND id IN ($marks) AND (speaker_label_source IS NULL OR speaker_label_source != ?)',
      [isUser ? 1 : 0, isUser ? null : personId, source, conversationId, ...ids, 'manual'],
    );
    return _db.db.updatedRows;
  }

  /// Reassigns every segment of a deleted person to unnamed (no person, no
  /// owner flag) so the transcript never shows a name that no longer exists.
  int clearPerson(String personId) {
    _db.db.execute(
      'UPDATE transcript_segments SET person_id = NULL, is_user = 0 '
      'WHERE person_id = ?',
      [personId],
    );
    return _db.db.updatedRows;
  }

  /// One conversation's speaker-labelled segments for the recording-speakers
  /// wire (a single member: the whole capture, offset 0). Empty when the
  /// conversation is missing.
  List<TranscriptSegment> recordingLines(String conversationId) => segments(conversationId);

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

  /// How long kept capture outlives its finalize. The app's one retention setting
  /// (owner decision 2026-12-08): 7 days by default, 1–30 allowed, 30 the longest.
  /// A standalone backend that never receives the setting also uses 7.
  static const defaultAudioRetentionDays = 7;
  static const maxAudioRetentionDays = 30;
  static const _audioRetentionDaysKey = 'audio_retention_days';

  /// The setting the app pushed, clamped to 1–30 so a bad value can never keep
  /// audio forever or delete it the moment it lands.
  int get audioRetentionDays {
    final stored = int.tryParse(_db.getSetting(_audioRetentionDaysKey) ?? '');
    return (stored ?? defaultAudioRetentionDays).clamp(1, maxAudioRetentionDays);
  }

  void setAudioRetentionDays(int days) =>
      _db.setSetting(_audioRetentionDaysKey, '${days.clamp(1, maxAudioRetentionDays)}');

  Duration get conversationAudioRetention => Duration(days: audioRetentionDays);

  /// Sweeps kept capture past the current retention setting. Returns the number
  /// of rows removed.
  int sweepConversationAudioNow() => sweepConversationAudio(conversationAudioRetention);

  /// Appends one chunk of a live capture. Rows accumulate in arrival order;
  /// [conversationAudio] concatenates them by `id`. [codec] is `pcm16` (raw) or
  /// `opus` (WAL-framed, ~8× smaller); [sourcePath] is set for a row that
  /// references the app's retained WAL instead of storing a second copy.
  void appendConversationAudio(
    String conversationId,
    Uint8List audio, {
    int sampleRate = 16000,
    String codec = 'pcm16',
    String? sourcePath,
  }) {
    _db.db.execute(
      'INSERT INTO conversation_audio (conversation_id, pcm, sample_rate, created_at, codec, source_path) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        conversationId,
        // `pcm` holds the stored bytes whatever the codec: raw PCM16 or the
        // WAL-framed opus blob; a source_path row stores none.
        sourcePath == null ? audio : null,
        sampleRate,
        DateTime.now().toIso8601String(),
        codec,
        sourcePath,
      ],
    );
  }

  /// Appends [pcm16] encoded as WAL-framed Opus, falling back to raw PCM when
  /// the encoder is unavailable. ~8× smaller than PCM; the retention sweep and
  /// every reader handle both. The fallback keeps a `pcm16-batch` codec (raw
  /// bytes, decoded like `pcm16`) so a batch lane that lost libopus is still
  /// distinguishable from a live `/v4/listen` row — the playback basis depends
  /// on that (D-B13-1/-2, M10-notes4).
  void appendConversationAudioCompressed(String conversationId, Uint8List pcm16, {int sampleRate = 16000}) {
    Uint8List? opus;
    try {
      opus = encodeKeptAudio(pcm16);
    } catch (_) {
      opus = null;
    }
    appendConversationAudio(
      conversationId,
      opus ?? pcm16,
      sampleRate: sampleRate,
      codec: opus == null ? 'pcm16-batch' : 'opus',
    );
  }

  /// The whole capture stored for [conversationId], or null when no audio
  /// was kept (diarization off, desktop `from-segments`, already expired).
  /// The sample rate is the first row's — the capture's primary rate, so the
  /// WAV header and the spans math agree (a mid-capture rate change would
  /// already produce a broken concatenation). Each row is decoded from its
  /// stored [codec] so an opus chunk and a raw chunk concatenate into one PCM
  /// stream.
  ({Uint8List pcm, int sampleRate})? conversationAudio(String conversationId) {
    final rows = _db.db.select(
      'SELECT pcm, sample_rate, codec, source_path FROM conversation_audio WHERE conversation_id = ? ORDER BY id ASC',
      [conversationId],
    );
    if (rows.isEmpty) return null;
    final sampleRate = rows.first['sample_rate'] as int? ?? 16000;
    final builder = BytesBuilder(copy: false);
    for (final r in rows) {
      builder.add(_decodeAudioRow(r));
    }
    return (pcm: builder.takeBytes(), sampleRate: sampleRate);
  }

  /// Decodes one stored audio row to PCM16. A `source_path` row reads the WAL
  /// file the app retained (no copy); an `opus` row decodes its framed packets;
  /// everything else is raw PCM. Any failure returns the raw bytes so audio is
  /// never silently lost — a corrupt opus blob degrades to noise, not silence.
  Uint8List _decodeAudioRow(Map<String, Object?> row) {
    final sourcePath = row['source_path'] as String?;
    if (sourcePath != null && sourcePath.isNotEmpty) {
      try {
        final file = File(sourcePath);
        if (file.existsSync()) {
          final frames = parseWalFrames(file.readAsBytesSync());
          final decoded = decodeWalFramesToPcm(frames, defaultOpusFrameDecoderFactory());
          return decoded.pcm16;
        }
      } catch (_) {
        // fall through to stored bytes (usually none)
      }
    }
    final codec = row['codec'] as String? ?? 'pcm16';
    final bytes = (row['pcm'] as Uint8List?) ?? Uint8List(0);
    if (codec == 'opus') {
      final pcm = decodeKeptAudio(bytes);
      if (pcm != null) return pcm;
    }
    return bytes;
  }

  /// Moves the kept audio when the client id arrives after audio already
  /// landed under the server-minted placeholder.
  void rekeyConversationAudio(String from, String to) {
    if (from == to) return;
    _db.db.execute('UPDATE conversation_audio SET conversation_id = ? WHERE conversation_id = ?', [to, from]);
  }

  /// Moves live-streamed segments the same way [rekeyConversationAudio] moves
  /// the kept audio when the real client id arrives late.
  void rekeySegments(String from, String to) {
    if (from == to) return;
    _db.db.execute('UPDATE transcript_segments SET conversation_id = ? WHERE conversation_id = ?', [to, from]);
  }

  /// Appends streamed segments without clearing prior ones — the continuation
  /// shape `from-segments` uses for chunked uploads under a stable id.
  void appendSegments(String conversationId, List<TranscriptSegment> segs) {
    for (final s in segs) {
      _insertSegment(conversationId, s);
    }
  }

  /// The newest kept-audio conversation that has no conversations row yet —
  /// the local notion of "the in-progress conversation". Null when nothing is
  /// waiting to be processed.
  String? latestKeptAudioConversationId() {
    final rows = _db.db.select(
      'SELECT conversation_id FROM conversation_audio '
      'WHERE conversation_id NOT IN (SELECT id FROM conversations) '
      'ORDER BY created_at DESC, id DESC LIMIT 1',
    );
    return rows.isEmpty ? null : rows.first['conversation_id'] as String;
  }

  /// Mints the conversations row for a kept capture so its audio and streamed
  /// segments become a readable conversation. `started_at` backs off from the
  /// first row's arrival by that row's length (the capture's start).
  void mintKeptConversation(String id) {
    final rows = conversationAudioRows(id);
    if (rows.isEmpty) return;
    final first = rows.first;
    final seconds = first.bytes / (first.sampleRate * 2);
    final startedAt = first.createdAt.subtract(Duration(milliseconds: (seconds * 1000).round()));
    upsert(
      Conversation(
        id: id,
        startedAt: startedAt,
        finishedAt: rows.last.createdAt,
        status: 'completed',
        source: 'phone',
        transcript: segments(id),
      ),
    );
  }

  void clearConversationAudio(String conversationId) =>
      _db.db.execute('DELETE FROM conversation_audio WHERE conversation_id = ?', [conversationId]);

  /// Drops kept audio past the retention age. Returns the number of rows
  /// removed.
  int sweepConversationAudio(Duration maxAge) {
    final cutoff = DateTime.now().subtract(maxAge).toIso8601String();
    _db.db.execute('DELETE FROM conversation_audio WHERE created_at < ?', [cutoff]);
    return _db.db.updatedRows;
  }

  /// Whether any kept-audio row exists for [conversationId] — a flag check
  /// that never loads the PCM.
  bool hasConversationAudio(String conversationId) =>
      _db.db.select('SELECT 1 FROM conversation_audio WHERE conversation_id = ? LIMIT 1', [conversationId]).isNotEmpty;

  /// Whether every kept row of [conversationId] came from the two batch lanes —
  /// the WAL reference (`codec='wal'`) or the compressed capture
  /// (`codec='opus'`). Only those lanes accumulate each chunk's transcript
  /// start on the kept-PCM basis, so only such a conversation may put
  /// `wall_offset == artifact_offset` (D-B13-1/-2, M10-notes4). Any raw PCM16
  /// row means the `/v4/listen` live lane stored it as-is (it writes one every
  /// 10 s); that conversation keeps the `created_at - len` basis, which corrects
  /// the drift a failed STT batch or a reconnect leaves. A compressed row is
  /// stored as `codec 'opus'` or, when libopus is absent, `'pcm16-batch'`; both
  /// count as batch lane, so such a conversation stays on the new basis.
  bool _allBatchAudio(String conversationId) {
    final rows = _db.db.select('SELECT codec FROM conversation_audio WHERE conversation_id = ?', [conversationId]);
    if (rows.isEmpty) return false;
    return rows.every((r) {
      final codec = r['codec'] as String? ?? 'pcm16';
      return codec == 'wal' || codec == 'opus' || codec == 'pcm16-batch';
    });
  }

  /// Offset (in artifact seconds) a batch-lane chunk's transcript should start
  /// at when it joins [conversationId]: the kept-audio length so far, on the
  /// same basis as the batch-lane spans. Null when the conversation is new
  /// (nothing kept yet) or holds any live PCM16 row — then the caller keeps the
  /// transcript-last-end offset, exactly as before (M10-notes4).
  double? batchAudioOffset(String conversationId) {
    if (!_allBatchAudio(conversationId)) return null;
    final rows = _db.db.select(
      'SELECT pcm, sample_rate, codec, source_path FROM conversation_audio WHERE conversation_id = ? ORDER BY id ASC',
      [conversationId],
    );
    if (rows.isEmpty) return null;
    final sampleRate = rows.first['sample_rate'] as int? ?? 16000;
    var seconds = 0.0;
    for (final r in rows) {
      seconds += _decodeAudioRow(r).length / (sampleRate * 2);
    }
    return seconds;
  }

  /// Per-row kept-audio layout (byte count, sample rate, arrival time), in
  /// `id` order. Rows partition the kept capture: concatenated bytes are the
  /// playback artifact, and each row's `created_at` is the wall-clock moment
  /// its bytes ended, anchoring that row on the conversation's timeline.
  List<({int bytes, int sampleRate, DateTime createdAt})> conversationAudioRows(String conversationId) => [
    for (final r in _db.db.select(
      'SELECT pcm, sample_rate, created_at, codec, source_path FROM conversation_audio '
      'WHERE conversation_id = ? ORDER BY id ASC',
      [conversationId],
    ))
      (
        // Byte count of the *decoded* PCM (the playback spans index the PCM
        // stream), so an opus/source row reports its true duration, not the
        // compressed size.
        bytes: _decodeAudioRow(r).length,
        sampleRate: r['sample_rate'] as int? ?? 16000,
        createdAt: DateTime.parse(r['created_at'] as String),
      ),
  ];

  /// Playback wiring for a kept capture, in the remote wire shapes the app
  /// already consumes: one `audio_files` entry (so `hasAudio()` turns the
  /// player on) and a `conversation_audio` spans stamp mapping seconds to byte
  /// offsets in the concatenated PCM. Null when nothing was kept.
  ///
  /// D-B13-1/-2 (M10): the spans' `wall_offset` basis depends on where the kept
  /// rows came from (M10-notes4 §2):
  ///  * All rows from the two batch lanes (`codec 'wal'`/`'opus'`/`'pcm16-batch'`): those lanes
  ///    accumulate each chunk's transcript start on the kept-PCM basis, so
  ///    `wall_offset == artifact_offset` — a transcript line lands exactly on
  ///    the second of audio that produced it. The old basis (`created_at - len`,
  ///    the write moment) put lines past their audio (G2a/G2c).
  ///  * Any live `/v4/listen` PCM16 row: keep `created_at - len`, which corrects
  ///    the drift a failed STT batch or a reconnect leaves; those conversations
  ///    are unchanged from before (never worse).
  /// Computed on read, old conversations need no migration; a span's `len` is
  /// its PCM length on both bases.
  ({Map<String, Object?> audioFile, Map<String, Object?> conversationAudio})? conversationAudioWire(
    String conversationId,
    DateTime startedAt,
  ) {
    final rows = conversationAudioRows(conversationId);
    if (rows.isEmpty) return null;
    final fileId = 'local-$conversationId';
    final sampleRate = rows.first.sampleRate;
    final batchBasis = _allBatchAudio(conversationId);
    final spans = <Map<String, Object?>>[];
    final chunkTimestamps = <double>[];
    var artifact = 0.0;
    var wallEnd = 0.0;
    for (final r in rows) {
      final len = r.bytes / (sampleRate * 2);
      final double wallStart;
      if (batchBasis) {
        // One basis: the piece's wall position is where its bytes sit in the
        // concatenated artifact, which is where the transcript line that
        // produced it starts (the batch lanes accumulate PCM offsets).
        wallStart = artifact;
      } else {
        // Live capture: anchor on the write moment minus its own length, so a
        // reconnect/batch gap in `created_at` still places the row correctly.
        final rowEnd = r.createdAt.difference(startedAt).inMilliseconds / 1000;
        wallStart = rowEnd - len < 0 ? 0.0 : rowEnd - len;
      }
      spans.add({'file_id': fileId, 'wall_offset': wallStart, 'artifact_offset': artifact, 'len': len});
      chunkTimestamps.add(r.createdAt.millisecondsSinceEpoch / 1000);
      artifact += len;
      if (wallStart + len > wallEnd) wallEnd = wallStart + len;
    }
    return (
      audioFile: {
        'id': fileId,
        'uid': 'local-dev-user',
        'conversation_id': conversationId,
        'chunk_timestamps': chunkTimestamps,
        'provider': 'local',
        'started_at': startedAt.toIso8601String(),
        'duration': artifact,
      },
      conversationAudio: {
        'audio_files_fingerprint': fileId,
        'built_at': DateTime.now().toIso8601String(),
        'captured_duration': artifact,
        'content_type': 'audio/wav',
        'duration': wallEnd > artifact ? wallEnd : artifact,
        'spans': spans,
      },
    );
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
    _db.db.execute('UPDATE conversations SET structured = ? WHERE id = ?', [jsonEncode(payload), id]);
  }

  // ---- apps ----

  /// Ids of apps the user has enabled (the `apps` table's `enabled=1`). The
  /// router seeds the table from its catalog on startup; an empty table simply
  /// reports nothing enabled.
  List<String> enabledAppIds() => [
    for (final r in _db.db.select('SELECT id FROM apps WHERE enabled = 1')) r['id'] as String,
  ];

  /// The enabled state a client toggled. Also inserts a row (with blank card
  /// metadata) when the id was never seeded, so the toggle is durable.
  void setAppEnabled(String id, bool enabled) {
    _db.db.execute(
      'INSERT INTO apps (id, name, description, enabled, created_at) VALUES (?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET enabled = excluded.enabled',
      [id, '', '', enabled ? 1 : 0, DateTime.now().toIso8601String()],
    );
  }

  /// Seeds one app card from the catalog. An existing row keeps its `enabled`
  /// — the user's toggle outlives a restart — while card metadata refreshes.
  void upsertAppRow(String id, {required String name, required String description, required bool enabled}) {
    _db.db.execute(
      'INSERT INTO apps (id, name, description, enabled, created_at) VALUES (?, ?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET name = excluded.name, description = excluded.description',
      [id, name, description, enabled ? 1 : 0, DateTime.now().toIso8601String()],
    );
  }

  /// Registers a user-added app (an MCP server) as a full wire card. The row
  /// starts enabled — the user just added it — and a re-registration of the
  /// same id refreshes the card without touching the toggle.
  void upsertRegisteredApp(Map<String, dynamic> card) {
    final id = card['id'] as String;
    _db.db.execute(
      'INSERT INTO apps (id, name, description, enabled, created_at, card) VALUES (?, ?, ?, 1, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET name = excluded.name, description = excluded.description, '
      'card = excluded.card',
      [id, '${card['name'] ?? ''}', '${card['description'] ?? ''}', DateTime.now().toIso8601String(), jsonEncode(card)],
    );
  }

  /// Every user-registered app card, with `enabled` reflecting the persisted
  /// toggle (the card body always says enabled; the row is the truth).
  List<Map<String, dynamic>> registeredApps() {
    final rows = _db.db.select("SELECT enabled, card FROM apps WHERE card IS NOT NULL AND card != ''");
    final out = <Map<String, dynamic>>[];
    for (final r in rows) {
      final decoded = jsonDecode(r['card'] as String);
      if (decoded is! Map) continue;
      out.add({...Map<String, dynamic>.from(decoded), 'enabled': r['enabled'] == 1});
    }
    return out;
  }

  /// Tools of enabled registered apps that carry an MCP server URL — the set
  /// the chat loop may run server-side. Empty when nothing was registered.
  List<({String appId, String url, Map<String, dynamic> tool})> enabledMcpTools() {
    final out = <({String appId, String url, Map<String, dynamic> tool})>[];
    for (final row in _db.db.select(
      "SELECT id, card FROM apps WHERE enabled = 1 AND card IS NOT NULL AND card != ''",
    )) {
      final decoded = jsonDecode(row['card'] as String);
      if (decoded is! Map) continue;
      final card = Map<String, dynamic>.from(decoded);
      final ext = card['external_integration'];
      final url = ext is Map ? ext['mcp_server_url'] as String? : null;
      final tools = card['chat_tools'];
      if (url == null || url.isEmpty || tools is! List) continue;
      for (final t in tools) {
        if (t is Map) {
          out.add((appId: row['id'] as String, url: url, tool: Map<String, dynamic>.from(t)));
        }
      }
    }
    return out;
  }

  /// Whether [id] is a registered (user-added) app rather than a seeded card.
  bool isRegisteredApp(String id) =>
      _db.db.select("SELECT 1 FROM apps WHERE id = ? AND card IS NOT NULL AND card != '' LIMIT 1", [id]).isNotEmpty;

  /// Removes a user-registered app (the client's delete-app action).
  void deleteRegisteredApp(String id) => _db.db.execute('DELETE FROM apps WHERE id = ? AND card IS NOT NULL', [id]);
}
