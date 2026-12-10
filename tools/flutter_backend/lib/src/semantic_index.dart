import 'dart:convert';
import 'dart:math' show sqrt;

import 'db.dart';
import 'provider_surfaces.dart';

/// One contract-shaped transcript segment a conversation search may point a
/// snippet back to. Kept independent of the wire model so the index store
/// stays a pure-SQLite layer.
class IndexedSegment {
  const IndexedSegment({required this.text, required this.start, required this.end, this.speaker = 'SPEAKER_00'});

  final String text;
  final double start;
  final double end;
  final String speaker;
}

/// Title/overview/transcript of one conversation, as the indexer needs it.
class ConversationText {
  const ConversationText({required this.id, this.title = '', this.overview = '', this.segments = const []});

  final String id;
  final String title;
  final String overview;
  final List<IndexedSegment> segments;
}

/// One ranked chunk of a conversation, with the text a search snippet shows.
class ChunkMatch {
  ChunkMatch({
    required this.conversationId,
    required this.kind,
    required this.text,
    required this.score,
    this.start,
    this.end,
  });

  final String conversationId;

  /// `title`, `overview` or `transcript`.
  final String kind;
  final String text;
  final double score;
  final double? start;
  final double? end;
}

/// Semantic conversation index over the same on-device bge vectors that back
/// memory search. One conversation is split into chunks — its title, its
/// overview, and ~30-second transcript blocks — each embedded and stored as
/// JSON in SQLite. Search embeds the query once and ranks every chunk by
/// cosine; the caller folds per-conversation best scores and attaches the
/// winning chunk as a snippet.
///
/// A conversation's signature tracks what was indexed: rebuilds are skipped
/// when it is unchanged, so sync hooks and the resumable backfill sweep are
/// cheap. No embed engine ⇒ nothing is stored/served and callers fall back to
/// keyword search.
class ConversationSemanticIndex {
  ConversationSemanticIndex(this._db);

  final LocalDb _db;

  /// Transcript blocks this long (seconds) become one chunk. Short enough that
  /// a snippet points near the matched sentence, long enough that bge still
  /// gets context.
  static const double transcriptChunkSeconds = 30;
  static const int _maxChunkChars = 480;

  /// One embedding request per conversation never exceeds this many chunks, so
  /// a long transcript does not blow a single engine call's batch.
  static const int _embedBatch = 16;

  // ---- indexing ----

  /// The content signature the stored chunks were written at, or null when the
  /// conversation was never indexed. A mismatch means [reindex] must run.
  String? indexedSignature(String conversationId) {
    final rows = _db.db.select('SELECT signature FROM conversation_index_state WHERE conversation_id = ?', [
      conversationId,
    ]);
    return rows.isEmpty ? null : rows.first['signature'] as String?;
  }

  /// Stable signature of what will be indexed — changes when the title,
  /// overview or transcript text/spans change. Empty transcript still signs
  /// the empty state so an empty conversation is not re-embedded forever.
  static String signatureOf(ConversationText c) {
    final buf = StringBuffer()
      ..write(c.title)
      ..write('\u0001')
      ..write(c.overview);
    for (final s in c.segments) {
      buf
        ..write('\u0002')
        ..write(s.start.toStringAsFixed(2))
        ..write('|')
        ..write(s.end.toStringAsFixed(2))
        ..write('|')
        ..write(s.text);
    }
    return buf.toString();
  }

  /// Chunks the conversation text into [kind,text,start,end] tuples in order:
  /// title, overview, then transcript blocks of [transcriptChunkSeconds].
  ///
  /// A single segment longer than [_maxChunkChars] is split mid-text: B7c real
  /// transcripts fused a whole ~60 s line into one long ASR segment, and
  /// keeping it as one chunk let the dominant topic (e.g. 装修/家具) dilute the
  /// bge mean-pooled vector so a genuinely relevant topic (单车链条) could not
  /// rank — the wrong conversation came first (C5). Splitting keeps each topic
  /// its own embedding, so the matching chunk wins.
  static List<({String kind, String text, double? start, double? end})> chunk(ConversationText c) {
    final out = <({String kind, String text, double? start, double? end})>[];
    if (c.title.trim().isNotEmpty) out.add((kind: 'title', text: c.title.trim(), start: null, end: null));
    if (c.overview.trim().isNotEmpty) out.add((kind: 'overview', text: c.overview.trim(), start: null, end: null));
    var buf = StringBuffer();
    var blockStart = 0.0;
    var blockEnd = 0.0;
    void flush() {
      final text = buf.toString().trim();
      buf = StringBuffer();
      if (text.isNotEmpty) {
        out.add((kind: 'transcript', text: _clip(text), start: blockStart, end: blockEnd));
      }
    }

    for (final s in c.segments) {
      final text = s.text.trim();
      if (text.isEmpty) continue;
      if (text.length > _maxChunkChars) {
        // An over-long single segment: flush what is buffered, then emit its
        // pieces with the segment's [start,end] split proportionally by chars.
        flush();
        final span = s.end - s.start;
        var consumed = 0;
        for (final piece in _splitText(text, _maxChunkChars)) {
          final pieceStart = s.start + span * (consumed / text.length);
          consumed += piece.length;
          final pieceEnd = s.start + span * (consumed / text.length);
          out.add((kind: 'transcript', text: piece, start: pieceStart, end: pieceEnd));
        }
        continue;
      }
      if (buf.isEmpty) {
        blockStart = s.start;
      } else if (s.end - blockStart > transcriptChunkSeconds || buf.length > _maxChunkChars) {
        flush();
        blockStart = s.start;
      }
      if (buf.isNotEmpty) buf.write(' ');
      buf.write(text);
      blockEnd = s.end;
    }
    flush();
    return out;
  }

  /// Splits [text] into pieces of at most [maxChars], preferring punctuation
  /// boundaries (Chinese and ASCII) so a topic is not cut mid-sentence.
  static List<String> _splitText(String text, int maxChars) {
    final pieces = <String>[];
    var start = 0;
    while (start < text.length) {
      final end = start + maxChars;
      if (end >= text.length) {
        final tail = text.substring(start).trim();
        if (tail.isNotEmpty) pieces.add(tail);
        break;
      }
      final floor = start + maxChars ~/ 4;
      var cut = -1;
      for (var i = end; i > floor; i--) {
        if ('。！？；，、.!?; '.contains(text[i - 1])) {
          cut = i;
          break;
        }
      }
      if (cut < 0) cut = end;
      final piece = text.substring(start, cut).trim();
      if (piece.isNotEmpty) pieces.add(piece);
      start = cut;
    }
    return pieces;
  }

  static String _clip(String text) => text.length <= _maxChunkChars ? text : text.substring(0, _maxChunkChars);

  /// (Re)builds the searchable chunk text for one conversation when its
  /// signature changed, then embeds any chunk still missing a vector when
  /// [embed] is given. Text is stored even without an engine, so keyword search
  /// always works; vectors are added later by [embedMissingChunks] once the
  /// model is installed (the resumable backfill). Never throws on an embed
  /// failure — it stores text and leaves those vectors for the next backfill.
  Future<bool> reindex(ConversationText c, {EmbedSurface? embed}) async {
    final signature = signatureOf(c);
    var rebuilt = false;
    if (indexedSignature(c.id) != signature) {
      final chunks = chunk(c);
      _deleteChunks(c.id);
      for (var i = 0; i < chunks.length; i++) {
        _db.db.execute(
          'INSERT INTO conversation_chunks (conversation_id, kind, chunk_index, text, start, end, embedding) '
          'VALUES (?, ?, ?, ?, ?, ?, NULL)',
          [c.id, chunks[i].kind, i, chunks[i].text, chunks[i].start, chunks[i].end],
        );
      }
      _writeState(c.id, signature, chunks.length);
      rebuilt = true;
    }
    if (embed != null) {
      try {
        await embedMissingChunks(c.id, embed);
      } catch (_) {
        // No engine / engine error: the text stays, the vectors wait.
      }
    }
    return rebuilt;
  }

  /// Embeds every chunk of [conversationId] that has no vector yet, in bounded
  /// batches. Idempotent and resumable: already-embedded chunks are skipped, so
  /// a sweep killed midway resumes where it stopped on the next call. Throws
  /// only on the embed call, which the caller catches.
  Future<int> embedMissingChunks(String conversationId, EmbedSurface embed) async {
    final rows = _db.db.select(
      'SELECT id, text FROM conversation_chunks WHERE conversation_id = ? AND embedding IS NULL ORDER BY chunk_index ASC',
      [conversationId],
    );
    if (rows.isEmpty) return 0;
    var embedded = 0;
    for (var i = 0; i < rows.length; i += _embedBatch) {
      final end = i + _embedBatch > rows.length ? rows.length : i + _embedBatch;
      final batch = rows.sublist(i, end);
      final vectors = await embed.embed([for (final r in batch) r['text'] as String]);
      for (var j = 0; j < batch.length && j < vectors.length; j++) {
        final v = vectors[j];
        if (v.isEmpty) continue;
        _db.db.execute('UPDATE conversation_chunks SET embedding = ? WHERE id = ?', [jsonEncode(v), batch[j]['id']]);
        embedded++;
      }
    }
    return embedded;
  }

  void _writeState(String conversationId, String signature, int chunkCount) {
    _db.db.execute(
      'INSERT INTO conversation_index_state (conversation_id, signature, chunk_count, indexed_at) '
      'VALUES (?, ?, ?, ?) ON CONFLICT(conversation_id) DO UPDATE SET '
      'signature = excluded.signature, chunk_count = excluded.chunk_count, indexed_at = excluded.indexed_at',
      [conversationId, signature, chunkCount, DateTime.now().toIso8601String()],
    );
  }

  void _deleteChunks(String conversationId) =>
      _db.db.execute('DELETE FROM conversation_chunks WHERE conversation_id = ?', [conversationId]);

  /// Drops a conversation's vectors and state — a delete must not leave a hit
  /// pointing at a gone conversation.
  void remove(String conversationId) {
    _deleteChunks(conversationId);
    _db.db.execute('DELETE FROM conversation_index_state WHERE conversation_id = ?', [conversationId]);
  }

  void clear() {
    _db.db.execute('DELETE FROM conversation_chunks');
    _db.db.execute('DELETE FROM conversation_index_state');
  }

  /// Conversations whose stored signature differs from [current] (or is
  /// missing). [current] maps conversation id → current signature; ids it does
  /// not carry are ignored. Order follows [current]'s iteration.
  List<String> staleConversationIds(Map<String, String> current, {int limit = 20}) {
    if (current.isEmpty) return const [];
    final rows = _db.db.select('SELECT conversation_id, signature FROM conversation_index_state');
    final stored = {for (final r in rows) r['conversation_id'] as String: r['signature'] as String?};
    final out = <String>[];
    for (final entry in current.entries) {
      if (stored[entry.key] != entry.value) out.add(entry.key);
      if (out.length >= limit) break;
    }
    return out;
  }

  int get chunkCount => _db.db.select('SELECT COUNT(*) AS n FROM conversation_chunks').first['n'] as int;

  bool get hasVectors =>
      _db.db.select('SELECT 1 FROM conversation_chunks WHERE embedding IS NOT NULL LIMIT 1').isNotEmpty;

  // ---- search ----

  /// Ranks every stored chunk against [queryVector] and returns the per-
  /// conversation best hit, highest score first. Null when nothing is indexed
  /// yet (callers fall back to keyword). Vectors of another dimension are
  /// skipped: they are not comparable to the current model.
  List<ChunkMatch>? searchVector(List<double> queryVector, {int limit = 20}) {
    final q = _normalize(queryVector);
    if (q == null || !hasVectors) return null;
    final rows = _db.db.select('SELECT * FROM conversation_chunks WHERE embedding IS NOT NULL');
    final best = <String, ChunkMatch>{};
    for (final r in rows) {
      final v = _decode(r['embedding'] as String?);
      if (v == null || v.length != q.length) continue;
      final nv = _normalize(v);
      if (nv == null) continue;
      var dot = 0.0;
      for (var i = 0; i < nv.length; i++) {
        dot += nv[i] * q[i];
      }
      final id = r['conversation_id'] as String;
      final prev = best[id];
      if (prev == null || dot > prev.score) {
        best[id] = ChunkMatch(
          conversationId: id,
          kind: r['kind'] as String? ?? 'transcript',
          text: r['text'] as String? ?? '',
          score: dot,
          start: (r['start'] as num?)?.toDouble(),
          end: (r['end'] as num?)?.toDouble(),
        );
      }
    }
    if (best.isEmpty) return null;
    final ranked = best.values.toList()..sort((a, b) => b.score.compareTo(a.score));
    return ranked.take(limit).toList();
  }

  /// Keyword hits over the indexed chunk text — the fallback when no embed
  /// engine is present. Matches title, overview and transcript alike (not just
  /// the most recent 50 conversations), so a substring search still reaches
  /// old conversations.
  List<ChunkMatch> keywordChunks(String query, {int limit = 20}) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return const [];
    final rows = _db.db.select('SELECT * FROM conversation_chunks WHERE lower(text) LIKE ? ORDER BY conversation_id', [
      '%$needle%',
    ]);
    final best = <String, ChunkMatch>{};
    for (final r in rows) {
      final id = r['conversation_id'] as String;
      final kind = r['kind'] as String? ?? 'transcript';
      final score = kind == 'transcript' ? 2.0 : (kind == 'title' ? 1.5 : 1.0);
      final prev = best[id];
      if (prev == null || score > prev.score) {
        best[id] = ChunkMatch(
          conversationId: id,
          kind: kind,
          text: r['text'] as String? ?? '',
          score: score,
          start: (r['start'] as num?)?.toDouble(),
          end: (r['end'] as num?)?.toDouble(),
        );
      }
    }
    final ranked = best.values.toList()
      ..sort((a, b) {
        final byScore = b.score.compareTo(a.score);
        return byScore != 0 ? byScore : a.conversationId.compareTo(b.conversationId);
      });
    return ranked.take(limit).toList();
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
