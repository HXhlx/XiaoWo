import 'package:sqlite3/sqlite3.dart';

/// Single-user local store. Mirrors the Omi Postgres/Firestore shape into one
/// SQLite file. Vector search is cosine over locally-stored embedding JSON
/// (replaces Pinecone/Typesense); keyword search is FTS-free LIKE.
class LocalDb {
  LocalDb(this._db);

  factory LocalDb.open(String path) => LocalDb(sqlite3.open(path));

  /// In-memory store for tests.
  factory LocalDb.inMemory() {
    final db = sqlite3.openInMemory();
    db.execute('PRAGMA foreign_keys = ON');
    return LocalDb(db);
  }

  final Database _db;

  static const _schema = '''
    CREATE TABLE IF NOT EXISTS settings (
      key TEXT PRIMARY KEY,
      value TEXT
    );
    CREATE TABLE IF NOT EXISTS conversations (
      id TEXT PRIMARY KEY,
      started_at TEXT,
      finished_at TEXT,
      status TEXT,
      source TEXT,
      language TEXT,
      title TEXT,
      visibility TEXT DEFAULT 'private',
      transcript_mode TEXT,
      structured TEXT,
      discarded INTEGER DEFAULT 0,
      geolocation TEXT
    );
    CREATE TABLE IF NOT EXISTS transcript_segments (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      conversation_id TEXT,
      text TEXT,
      start REAL,
      end REAL,
      speaker TEXT,
      person_id TEXT,
      is_user INTEGER,
      speaker_id_scope TEXT,
      speaker_label_source TEXT
    );
    CREATE TABLE IF NOT EXISTS chat_messages (
      id TEXT PRIMARY KEY,
      role TEXT,
      text TEXT,
      created_at TEXT
    );
    CREATE TABLE IF NOT EXISTS memories (
      id TEXT PRIMARY KEY,
      content TEXT,
      kind TEXT,
      source_conversation_id TEXT,
      created_at TEXT,
      embedding TEXT,
      visibility TEXT DEFAULT 'private',
      is_read INTEGER DEFAULT 0
    );
    CREATE TABLE IF NOT EXISTS action_items (
      id TEXT PRIMARY KEY,
      text TEXT,
      status TEXT,
      created_at TEXT,
      due_at TEXT,
      source TEXT,
      conversation_id TEXT
    );
    CREATE TABLE IF NOT EXISTS goals (
      id TEXT PRIMARY KEY,
      title TEXT,
      status TEXT,
      desired_outcome TEXT,
      created_at TEXT,
      updated_at TEXT
    );
    CREATE TABLE IF NOT EXISTS people (
      id TEXT PRIMARY KEY,
      name TEXT,
      created_at TEXT
    );
    CREATE TABLE IF NOT EXISTS daily_summaries (
      id TEXT PRIMARY KEY,
      date TEXT,
      content TEXT,
      created_at TEXT
    );
    CREATE TABLE IF NOT EXISTS folders (
      id TEXT PRIMARY KEY,
      name TEXT,
      color TEXT,
      description TEXT,
      icon TEXT,
      created_at TEXT,
      updated_at TEXT
    );
    CREATE TABLE IF NOT EXISTS voice_prefs (
      key TEXT PRIMARY KEY,
      value TEXT
    );
    CREATE TABLE IF NOT EXISTS apps (
      id TEXT PRIMARY KEY,
      name TEXT,
      description TEXT,
      enabled INTEGER DEFAULT 0,
      created_at TEXT
    );
    CREATE TABLE IF NOT EXISTS wal_frames (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      pcm BLOB,
      sample_rate INTEGER DEFAULT 16000,
      synced INTEGER DEFAULT 0,
      created_at TEXT
    );
    CREATE TABLE IF NOT EXISTS sync_ledger (
      id TEXT PRIMARY KEY,
      kind TEXT,
      created_at TEXT,
      payload TEXT
    );
    -- F32 mirror of memories.embedding for the sqlite-vector extension
    -- (vector_full_scan walks BLOBs; the JSON column stays the wire shape).
    -- Absent extension: the mirror stays empty and search uses the Dart
    -- cosine path.
    CREATE TABLE IF NOT EXISTS memory_vectors (
      memory_id TEXT PRIMARY KEY,
      embedding BLOB
    );
    -- Whole-capture audio `/v4/listen` keeps while a live conversation runs,
    -- so finalize can diarize it (speaker labels) and playback can serve it
    -- (conversation wire audio_files/conversation_audio + the
    -- v1/sync/audio/{id}/urls artifact). Rows stay for the 30-day retention;
    -- only a conversation delete or the age sweep removes them.
    CREATE TABLE IF NOT EXISTS conversation_audio (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      conversation_id TEXT,
      pcm BLOB,
      sample_rate INTEGER DEFAULT 16000,
      created_at TEXT,
      codec TEXT DEFAULT 'pcm16',
      source_path TEXT
    );
    -- Semantic conversation index: one row per chunk (title, overview, or a
    -- ~sentences/30s transcript block) with its bge vector as JSON. Cosine is
    -- computed in Dart exactly like `memories.embedding`; the app's search
    -- page reads the ranked conversations this table backs.
    -- `conversation_index_state` tracks the content signature a conversation
    -- was indexed at, so a transcript/title change reindexes it and a sweep can
    -- resume where it stopped.
    CREATE TABLE IF NOT EXISTS conversation_chunks (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      conversation_id TEXT,
      kind TEXT,
      chunk_index INTEGER,
      text TEXT,
      start REAL,
      end REAL,
      embedding TEXT
    );
    CREATE INDEX IF NOT EXISTS idx_conversation_chunks_conv ON conversation_chunks(conversation_id);
    CREATE TABLE IF NOT EXISTS conversation_index_state (
      conversation_id TEXT PRIMARY KEY,
      signature TEXT,
      chunk_count INTEGER DEFAULT 0,
      indexed_at TEXT
    );
    -- Per-person speaker voiceprint (campplus vector, JSON). Only ever written
    -- from kept capture audio on this device; never uploaded. `hits` is the
    -- number of samples merged (EMA observation count).
    CREATE TABLE IF NOT EXISTS person_voiceprints (
      person_id TEXT PRIMARY KEY,
      embedding TEXT,
      dim INTEGER,
      hits INTEGER DEFAULT 0,
      updated_at TEXT
    );
    -- Speech samples a person was taught from, for the person page's sample
    -- list. Each row is the wall-clock slice inside one kept capture; the
    -- bytes are read back from conversation_audio only while retained.
    CREATE TABLE IF NOT EXISTS speech_samples (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      person_id TEXT,
      conversation_id TEXT,
      start REAL,
      end REAL,
      created_at TEXT
    );
    -- Per-conversation speaker-cluster voiceprints computed at finalize, so a
    -- person's page can show which unnamed voices in earlier conversations
    -- sound like them (the `voice-matches` list) and a corrected label can be
    -- matched elsewhere without recomputing every old capture. Local only.
    CREATE TABLE IF NOT EXISTS speaker_cluster_voiceprints (
      conversation_id TEXT,
      speaker TEXT,
      embedding TEXT,
      dim INTEGER,
      start REAL,
      end REAL,
      talk_seconds REAL,
      updated_at TEXT,
      PRIMARY KEY (conversation_id, speaker)
    );
  ''';

  Future<void> migrate() async {
    _db.execute(_schema);
    // `apps.card` holds the full app JSON for rows the user registered (an
    // MCP server, a marketplace entry) instead of the seeded name/description
    // pair. Added after the table shipped, so existing stores need the ALTER.
    final cols = _db.select('PRAGMA table_info(apps)').map((r) => r['name'] as String).toSet();
    if (!cols.contains('card')) _db.execute('ALTER TABLE apps ADD COLUMN card TEXT');
    // Conversation place (owner decision 2026-12-11). Existing rows stay null.
    final convCols = _db.select('PRAGMA table_info(conversations)').map((r) => r['name'] as String).toSet();
    if (!convCols.contains('geolocation')) _db.execute('ALTER TABLE conversations ADD COLUMN geolocation TEXT');
    // Speaker identity + label provenance on transcript segments (naming a
    // speaker writes these; the wire carries them back to the clients).
    final segCols = _db.select('PRAGMA table_info(transcript_segments)').map((r) => r['name'] as String).toSet();
    for (final col in const [
      'person_id TEXT',
      'is_user INTEGER',
      'speaker_id_scope TEXT',
      'speaker_label_source TEXT',
    ]) {
      final name = col.split(' ').first;
      if (!segCols.contains(name)) _db.execute('ALTER TABLE transcript_segments ADD COLUMN $col');
    }
    // One-time backfill: rows written before `is_user` existed carry NULL there,
    // and their owner status survives only through the SPEAKER_00 convention.
    // Stamp that convention into the column once so `is_user` can be read as
    // authoritative (D-B7b-1) without de-owning legacy conversations. Only NULL
    // rows are touched, so a later explicit 0 is never overwritten.
    _db.execute(
      "UPDATE transcript_segments SET is_user = 1 WHERE is_user IS NULL AND (speaker IS NULL OR speaker = 'SPEAKER_00')",
    );
    _db.execute('UPDATE transcript_segments SET is_user = 0 WHERE is_user IS NULL');
    // Kept-capture audio added codec/source_path columns after shipping (D-B7b-5):
    // old rows stay PCM16 ('pcm16'), new phone rows may be Opus or reference a
    // WAL path instead of storing a second copy.
    final audioCols = _db.select('PRAGMA table_info(conversation_audio)').map((r) => r['name'] as String).toSet();
    if (!audioCols.contains('codec')) {
      _db.execute('ALTER TABLE conversation_audio ADD COLUMN codec TEXT DEFAULT \'pcm16\'');
    }
    if (!audioCols.contains('source_path')) _db.execute('ALTER TABLE conversation_audio ADD COLUMN source_path TEXT');
  }

  void close() => _db.close();

  Database get db => _db;

  // ---- settings ----
  void setSetting(String key, String value) {
    _db.execute(
      'INSERT INTO settings (key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
      [key, value],
    );
  }

  String? getSetting(String key) {
    final rows = _db.select('SELECT value FROM settings WHERE key = ?', [key]);
    return rows.isEmpty ? null : rows.first['value'] as String?;
  }
}
