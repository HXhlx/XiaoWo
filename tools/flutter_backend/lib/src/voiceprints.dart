import 'dart:convert';
import 'dart:math' show sqrt;

import 'db.dart';

/// Which of the three confidence tiers a voiceprint comparison lands in.
enum VoiceMatchTier {
  /// Very similar and clearly ahead of the runner-up: auto-label and learn
  /// from this sample (EMA merge into the person's voiceprint).
  match,

  /// Somewhat similar (or ambiguous between two people): auto-label so the
  /// app shows its "Likely name" confirm chips, but do not learn from it
  /// until the user confirms — a near-match must not drift the stored print.
  suggest,

  /// Not similar enough: leave the speaker unnamed (`SPEAKER_xx`).
  none,
}

/// Outcome of comparing one embedding against all stored person voiceprints.
class VoiceMatchResult {
  const VoiceMatchResult({required this.tier, this.personId, this.score = 0, this.second = 0});

  final VoiceMatchTier tier;
  final String? personId;
  final double score;
  final double second;

  static const none = VoiceMatchResult(tier: VoiceMatchTier.none);
}

/// Per-person speaker voiceprints, stored only on this device (never uploaded),
/// plus the speech samples each was taught from. Vectors are campplus
/// embeddings (the same model the diarizer bundles) kept as JSON.
///
/// Thresholds mirror cochlearimplant_flutter's `SpeakerService` /
/// `classifyRanked`: a confident match needs cosine ≥ [matchThreshold] (0.85)
/// and a lead over the runner-up of more than [gap] (0.15); anything at or
/// above [floor] (0.4) below that is a near-match to confirm. Multiple samples
/// merge with an EMA (alpha 0.2), so the print tracks a voice while still
/// resisting one odd recording.
class VoiceprintStore {
  VoiceprintStore(this._db);

  final LocalDb _db;

  static const double matchThreshold = 0.85;
  static const double floor = 0.4;
  static const double gap = 0.15;
  static const double mergeAlpha = 0.2;

  /// The stored print for [personId], or null when untaught.
  List<double>? voiceprint(String personId) {
    final rows = _db.db.select('SELECT embedding FROM person_voiceprints WHERE person_id = ?', [personId]);
    return rows.isEmpty ? null : _decode(rows.first['embedding'] as String?);
  }

  int hits(String personId) {
    final rows = _db.db.select('SELECT hits FROM person_voiceprints WHERE person_id = ?', [personId]);
    return rows.isEmpty ? 0 : (rows.first['hits'] as int? ?? 0);
  }

  /// Stores a first print outright (no prior vector) or replaces it when the
  /// dimension differs (a model swap makes the old vector incomparable).
  void saveVoiceprint(String personId, List<double> vector) {
    _db.db.execute(
      'INSERT INTO person_voiceprints (person_id, embedding, dim, hits, updated_at) '
      'VALUES (?, ?, ?, 1, ?) ON CONFLICT(person_id) DO UPDATE SET '
      'embedding = excluded.embedding, dim = excluded.dim, hits = excluded.hits, updated_at = excluded.updated_at',
      [personId, jsonEncode(vector), vector.length, DateTime.now().toIso8601String()],
    );
  }

  /// EMA-merges [vector] into the stored print: `new = (1-α)·old + α·vector`
  /// (α = [mergeAlpha]). A missing print (or a dimension mismatch) stores the
  /// new vector verbatim instead of blending incomparable vectors.
  void mergeVoiceprint(String personId, List<double> vector) {
    final old = voiceprint(personId);
    if (old == null || old.isEmpty || old.length != vector.length) {
      saveVoiceprint(personId, vector);
      return;
    }
    final merged = List<double>.generate(old.length, (i) => (1 - mergeAlpha) * old[i] + mergeAlpha * vector[i]);
    final normalized = _normalize(merged) ?? merged;
    _db.db.execute(
      'INSERT INTO person_voiceprints (person_id, embedding, dim, hits, updated_at) '
      'VALUES (?, ?, ?, 1, ?) ON CONFLICT(person_id) DO UPDATE SET '
      'embedding = excluded.embedding, dim = excluded.dim, hits = hits + 1, updated_at = excluded.updated_at',
      [personId, jsonEncode(normalized), normalized.length, DateTime.now().toIso8601String()],
    );
  }

  void deleteVoiceprint(String personId) =>
      _db.db.execute('DELETE FROM person_voiceprints WHERE person_id = ?', [personId]);

  /// Every taught person and their print, for a new conversation's scan.
  Map<String, List<double>> allVoiceprints() {
    final out = <String, List<double>>{};
    for (final r in _db.db.select('SELECT person_id, embedding FROM person_voiceprints')) {
      final v = _decode(r['embedding'] as String?);
      if (v != null) out[r['person_id'] as String] = v;
    }
    return out;
  }

  /// Classifies [query] against [stored] (personId → print). The owner is not
  /// represented here — the owner voiceprint lives on the app side and is never
  /// mixed into these person prints.
  VoiceMatchResult classify(List<double> query, Map<String, List<double>> stored) {
    if (stored.isEmpty) return VoiceMatchResult.none;
    final q = _normalize(query);
    if (q == null) return VoiceMatchResult.none;
    final scored = <(String, double)>[];
    for (final entry in stored.entries) {
      final v = _normalize(entry.value);
      if (v == null || v.length != q.length) continue;
      var dot = 0.0;
      for (var i = 0; i < v.length; i++) {
        dot += v[i] * q[i];
      }
      scored.add((entry.key, dot));
    }
    if (scored.isEmpty) return VoiceMatchResult.none;
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    final best = scored.first;
    final second = scored.length >= 2 ? scored[1].$2 : 0.0;
    if (best.$2 >= matchThreshold && best.$2 - second > gap) {
      return VoiceMatchResult(tier: VoiceMatchTier.match, personId: best.$1, score: best.$2, second: second);
    }
    if (best.$2 >= floor) {
      // Near-match or ambiguous pair: suggest the top person but flag it for
      // confirmation (overlap with a second close score counts here too).
      return VoiceMatchResult(tier: VoiceMatchTier.suggest, personId: best.$1, score: best.$2, second: second);
    }
    return VoiceMatchResult.none;
  }

  // ---- speech samples ----

  /// Records one taught-from slice (wall-clock seconds into its conversation's
  /// kept capture). The bytes are served back only while audio is retained.
  void addSpeechSample(String personId, String conversationId, double start, double end) {
    _db.db.execute(
      'INSERT INTO speech_samples (person_id, conversation_id, start, end, created_at) VALUES (?, ?, ?, ?, ?)',
      [personId, conversationId, start, end, DateTime.now().toIso8601String()],
    );
  }

  List<({String conversationId, double start, double end})> speechSamples(String personId) => [
    for (final r in _db.db.select(
      'SELECT conversation_id, start, end FROM speech_samples WHERE person_id = ? ORDER BY id ASC',
      [personId],
    ))
      (
        conversationId: r['conversation_id'] as String,
        start: (r['start'] as num).toDouble(),
        end: (r['end'] as num).toDouble(),
      ),
  ];

  /// Removes one sample by list index (the app's `speech-samples/{index}`
  /// delete). Returns true when a row was removed.
  bool deleteSpeechSample(String personId, int index) {
    final rows = _db.db.select('SELECT id FROM speech_samples WHERE person_id = ? ORDER BY id ASC', [personId]);
    if (index < 0 || index >= rows.length) return false;
    _db.db.execute('DELETE FROM speech_samples WHERE id = ?', [rows[index]['id']]);
    return true;
  }

  void deleteAllSpeechSamples(String personId) =>
      _db.db.execute('DELETE FROM speech_samples WHERE person_id = ?', [personId]);

  /// How many seconds of taught speech a person has, summed from samples.
  double speechSeconds(String personId) {
    var total = 0.0;
    for (final s in speechSamples(personId)) {
      final len = s.end - s.start;
      if (len > 0) total += len;
    }
    return total;
  }

  // ---- per-conversation cluster voiceprints (voice-matches source) ----

  /// Stores the voiceprint of one speaker cluster in a conversation, with the
  /// cluster's time span and talk duration. Replacing on re-diarize keeps the
  /// newest clustering authoritative.
  void saveClusterPrint(
    String conversationId,
    String speaker,
    List<double> vector, {
    required double start,
    required double end,
    required double talkSeconds,
  }) {
    _db.db.execute(
      'INSERT OR REPLACE INTO speaker_cluster_voiceprints '
      '(conversation_id, speaker, embedding, dim, start, end, talk_seconds, updated_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
      [
        conversationId,
        speaker,
        jsonEncode(vector),
        vector.length,
        start,
        end,
        talkSeconds,
        DateTime.now().toIso8601String(),
      ],
    );
  }

  void clearClusterPrints(String conversationId) =>
      _db.db.execute('DELETE FROM speaker_cluster_voiceprints WHERE conversation_id = ?', [conversationId]);

  /// Unnamed voices in earlier conversations that sound like [personId], best
  /// first. Excludes the conversation the person is already labelled in when
  /// [excludeConversationId] is given. Each row is the wire shape the client's
  /// `voice-matches` sheet renders.
  List<({String conversationId, String speaker, double score, double start, double end, double talkSeconds})>
  voiceMatches(String personId, {String? excludeConversationId, int limit = 20}) {
    final target = voiceprint(personId);
    if (target == null) return const [];
    final q = _normalize(target);
    if (q == null) return const [];
    final rows = _db.db.select('SELECT * FROM speaker_cluster_voiceprints');
    final out =
        <({String conversationId, String speaker, double score, double start, double end, double talkSeconds})>[];
    for (final r in rows) {
      final conversationId = r['conversation_id'] as String;
      if (conversationId == excludeConversationId) continue;
      final v = _decode(r['embedding'] as String?);
      final nv = v == null ? null : _normalize(v);
      if (nv == null || nv.length != q.length) continue;
      var dot = 0.0;
      for (var i = 0; i < nv.length; i++) {
        dot += nv[i] * q[i];
      }
      if (dot < floor) continue;
      out.add((
        conversationId: conversationId,
        speaker: r['speaker'] as String? ?? 'SPEAKER_00',
        score: dot,
        start: (r['start'] as num?)?.toDouble() ?? 0,
        end: (r['end'] as num?)?.toDouble() ?? 0,
        talkSeconds: (r['talk_seconds'] as num?)?.toDouble() ?? 0,
      ));
    }
    out.sort((a, b) => b.score.compareTo(a.score));
    return out.take(limit).toList();
  }

  static List<double>? _normalize(List<double> v) {
    var norm = 0.0;
    for (final x in v) {
      norm += x * x;
    }
    if (norm <= 0 || !norm.isFinite) return null;
    final inv = 1.0 / sqrt(norm);
    return [for (final x in v) x * inv];
  }

  static List<double>? _decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return null;
      return [for (final x in decoded) (x as num).toDouble()];
    } catch (_) {
      return null;
    }
  }
}
