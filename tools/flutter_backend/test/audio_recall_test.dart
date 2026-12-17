import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_backend/embedded.dart';
import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/knowledge.dart';
import 'package:flutter_backend/src/store.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:web_socket_channel/io.dart';

/// Playback-facing surface of the kept capture: the conversation wire, the
/// `/v1/sync/audio/{id}/urls` dense-artifact manifest, the WAV artifact,
/// photo capture instants, and memory source ids.
void main() {
  // 12s of PCM16 at 8 kHz — one 12s kept-audio row.
  final audio = Uint8List.fromList(List<int>.filled(8000 * 2 * 12, 7));

  test('conversation wire, /urls and /artifact serve the kept capture', () async {
    final (server, path) = await _boot();
    final db = _openSide(path);
    await _capture(
      server,
      audio,
      clientConversationId: 'c1',
      until: () => ConversationStore(db).conversationAudio('c1')?.pcm.length == audio.length,
    );
    _seedConversation(db, 'c1', startedAt: DateTime.now().subtract(const Duration(seconds: 12)));

    final conv = jsonDecode(await _get('${server.uri}/v1/conversations/c1')) as Map<String, dynamic>;
    // Client-decoder-required keys must all be present (GeneratedConversation
    // throws on a missing created_at / finished_at key / structured).
    for (final key in [
      'id',
      'started_at',
      'created_at',
      'finished_at',
      'structured',
      'transcript_segments',
      'visibility',
    ]) {
      expect(conv.containsKey(key), isTrue, reason: 'missing required wire key: $key');
    }
    expect(conv['recording'], isTrue, reason: 'kept audio flags the conversation');
    final files = conv['audio_files'] as List;
    expect(files, hasLength(1));
    expect((files.first as Map)['duration'], closeTo(12, 0.5));
    final stamp = conv['conversation_audio'] as Map<String, dynamic>;
    final spans = stamp['spans'] as List;
    expect(spans, isNotEmpty);
    expect((spans.first as Map)['wall_offset'], closeTo(0, 1));
    expect(stamp['captured_duration'], closeTo(12, 0.5));

    final urls = jsonDecode(await _get('${server.uri}/v1/sync/audio/c1/urls')) as Map<String, dynamic>;
    final dense = urls['conversation_audio'] as Map<String, dynamic>;
    expect(dense['status'], 'cached');
    final signed = dense['signed_url'] as String;
    expect(signed, contains('/v1/sync/audio/c1/artifact'));
    expect(dense['spans'] as List, isNotEmpty);

    final wav = await http.get(Uri.parse(signed));
    expect(wav.statusCode, 200, reason: wav.body);
    expect(wav.headers['content-type'], 'audio/wav');
    expect(wav.bodyBytes.length, 44 + audio.length);
    expect(String.fromCharCodes(wav.bodyBytes.sublist(0, 4)), 'RIFF');
    expect(ByteData.sublistView(wav.bodyBytes, 24, 28).getUint32(0, Endian.little), 8000);

    final recording = jsonDecode(await _get('${server.uri}/v1/conversations/c1/recording')) as Map<String, dynamic>;
    expect(recording['has_recording'], isTrue);
  });

  test('no kept audio keeps a well-formed empty answer', () async {
    final (server, _) = await _boot();
    final urls = jsonDecode(await _get('${server.uri}/v1/sync/audio/none/urls')) as Map<String, dynamic>;
    expect(urls['audio_files'], isEmpty);
    expect(urls.containsKey('conversation_audio'), isFalse);
    final recording = jsonDecode(await _get('${server.uri}/v1/conversations/none/recording')) as Map<String, dynamic>;
    expect(recording['has_recording'], isFalse);
  });

  test('image_chunk captured_at becomes the stored photo created_at', () async {
    final (server, path) = await _boot();
    final db = _openSide(path);
    final capturedAt = DateTime.now().subtract(const Duration(seconds: 5));
    await _photo(
      server,
      'c1',
      'QUJD',
      capturedAt: capturedAt,
      until: () => ConversationStore(db).photosOf('c1').isNotEmpty,
    );

    final photos = ConversationStore(db).photosOf('c1');
    expect(photos, hasLength(1));
    final stored = DateTime.parse(photos.single['created_at'] as String);
    expect(
      stored.millisecondsSinceEpoch,
      capturedAt.millisecondsSinceEpoch,
      reason: 'the capture instant survives the describe round-trip',
    );

    // No captured_at → the describe-completion moment lands instead.
    final before = DateTime.now();
    await _photo(server, 'c1', 'REVG', until: () => ConversationStore(db).photosOf('c1').length == 2);
    final second = DateTime.parse(ConversationStore(db).photosOf('c1').last['created_at'] as String);
    expect(second.isAfter(before.subtract(const Duration(milliseconds: 1))), isTrue);
  });

  test('memory search carries the source conversation id', () async {
    final (server, path) = await _boot();
    final db = _openSide(path);
    KnowledgeStore(db).upsertMemory(Memory(id: 'm1', content: 'remember the milk', sourceConversationId: 'c1'));
    final items = jsonDecode(await _get('${server.uri}/memory/search?query=milk')) as Map<String, dynamic>;
    final hits = items['items'] as List;
    expect(hits, hasLength(1));
    expect((hits.first as Map)['source_conversation_id'], 'c1');
  });

  test('multi-row kept audio maps to two spans with the artifact math intact', () async {
    final (server, path) = await _boot();
    final db = _openSide(path);
    final base = DateTime.now().subtract(const Duration(seconds: 30));
    // Two rows: 10s then 2s at 8 kHz, each stamped a wall-clock arrival.
    db.db.execute(
      'INSERT INTO conversation_audio (conversation_id, pcm, sample_rate, created_at) VALUES (?, ?, 8000, ?)',
      ['c2', Uint8List(160000), base.toIso8601String()],
    );
    db.db.execute(
      'INSERT INTO conversation_audio (conversation_id, pcm, sample_rate, created_at) VALUES (?, ?, 8000, ?)',
      ['c2', Uint8List(32000), base.add(const Duration(seconds: 12)).toIso8601String()],
    );
    _seedConversation(db, 'c2', startedAt: base);

    final conv = jsonDecode(await _get('${server.uri}/v1/conversations/c2')) as Map<String, dynamic>;
    final spans = (conv['conversation_audio'] as Map)['spans'] as List;
    expect(spans, hasLength(2));
    final first = spans.first as Map;
    final second = spans[1] as Map;
    expect(first['artifact_offset'], 0.0);
    expect(first['len'], 10.0);
    // D-B13-1/-2: a kept row's wall position is where its PCM sits in the
    // artifact (its cumulative second), which is where the transcript line that
    // produced it starts — not the wall-clock write moment.
    expect(first['wall_offset'], closeTo(0, 0.001));
    expect(second['artifact_offset'], 10.0);
    expect(second['len'], 2.0);
    expect(second['wall_offset'], closeTo(10, 0.001));
    expect((conv['conversation_audio'] as Map)['captured_duration'], 12.0);
  });

  test('(乙) a batch-lane conversation anchors each line where its audio sits (D-B13-1/2)', () async {
    final (server, path) = await _boot();
    final db = _openSide(path);
    // A batch-lane conversation (sync WAL / phone-mic) writes each chunk's kept
    // audio only after STT, so a row's created_at is its write moment, far behind
    // its audio. Model G2a: two 30s chunks contiguous from t=0, created_at at
    // 99.128s and 180s. Under the old `created_at - len` the first span's wall
    // was 69.128 and the second (150) came before it — a transcript line at its
    // real second (30.0) fell in a gap and strict taps reported unmappable.
    final base = DateTime.utc(2026, 12, 12, 17, 48, 31);
    // Both rows are `codec 'opus'` (batch lane), so the spans anchor at the audio
    // second, not the write moment.
    db.db.execute(
      'INSERT INTO conversation_audio (conversation_id, pcm, sample_rate, created_at, codec) VALUES (?, ?, 16000, ?, ?)',
      [
        'g2a',
        Uint8List(16000 * 2 * 30),
        base.add(const Duration(milliseconds: 99128)).toIso8601String(),
        'pcm16-batch',
      ],
    );
    db.db.execute(
      'INSERT INTO conversation_audio (conversation_id, pcm, sample_rate, created_at, codec) VALUES (?, ?, 16000, ?, ?)',
      [
        'g2a',
        Uint8List(16000 * 2 * 30),
        base.add(const Duration(milliseconds: 180000)).toIso8601String(),
        'pcm16-batch',
      ],
    );
    _seedConversation(db, 'g2a', startedAt: base);

    final conv = jsonDecode(await _get('${server.uri}/v1/conversations/g2a')) as Map<String, dynamic>;
    final spans = (conv['conversation_audio'] as Map)['spans'] as List;
    expect(spans, hasLength(2));
    // Each row's wall position equals its cumulative artifact second, matching
    // the transcript that was accumulated on the same PCM basis.
    expect((spans[0] as Map)['wall_offset'], closeTo(0, 0.001));
    expect((spans[0] as Map)['artifact_offset'], closeTo(0, 0.001));
    expect((spans[0] as Map)['len'], closeTo(30, 0.01));
    expect((spans[1] as Map)['wall_offset'], closeTo(30, 0.001));
    expect((spans[1] as Map)['artifact_offset'], closeTo(30, 0.001));
  });

  test('(甲) a live-capture conversation with a reconnect gap keeps created_at - len (unchanged)', () async {
    final (server, path) = await _boot();
    final db = _openSide(path);
    // The /v4/listen live lane stores raw PCM16 rows every 10s. A reconnect
    // leaves a wall-clock gap in created_at; the old `created_at - len` basis
    // places the post-reconnect row at its own real second. Keep it exactly so
    // these conversations are not worse than before (M10-notes4 §2).
    final base = DateTime.utc(2026, 12, 12, 17, 48, 31);
    // Row 1: 10s ending at t=10. Row 2: 10s ending at t=40 (a 20s disconnect gap).
    db.db.execute(
      'INSERT INTO conversation_audio (conversation_id, pcm, sample_rate, created_at) VALUES (?, ?, 16000, ?)',
      ['live', Uint8List(16000 * 2 * 10), base.add(const Duration(seconds: 10)).toIso8601String()],
    );
    db.db.execute(
      'INSERT INTO conversation_audio (conversation_id, pcm, sample_rate, created_at) VALUES (?, ?, 16000, ?)',
      ['live', Uint8List(16000 * 2 * 10), base.add(const Duration(seconds: 40)).toIso8601String()],
    );
    _seedConversation(db, 'live', startedAt: base);

    final conv = jsonDecode(await _get('${server.uri}/v1/conversations/live')) as Map<String, dynamic>;
    final spans = (conv['conversation_audio'] as Map)['spans'] as List;
    expect(spans, hasLength(2));
    // Old basis: wall = created_at - len. Row 1 -> 0, row 2 -> 30 (the reconnect
    // gap is preserved, so tapping the line after the gap lands at wall 30,
    // which maps to artifact 10 — exactly as before this change).
    expect((spans[0] as Map)['wall_offset'], closeTo(0, 0.001));
    expect((spans[1] as Map)['wall_offset'], closeTo(30, 0.001));
    expect((spans[1] as Map)['artifact_offset'], closeTo(10, 0.001));
  });

  test('POST /v1/conversations processes the live capture end to end', () async {
    final (server, path) = await _boot(stt: _TwoSegStt());
    final db = _openSide(path);
    await _capture(
      server,
      audio,
      clientConversationId: 'live1',
      until: () => ConversationStore(db).conversationAudio('live1')?.pcm.length == audio.length,
    );

    final res = await http.post(Uri.parse('${server.uri}/v1/conversations'), body: '{}');
    expect(res.statusCode, 200, reason: res.body);
    final body = jsonDecode(res.body) as Map<String, dynamic>;
    final conversation = body['conversation'] as Map<String, dynamic>;
    expect(conversation['id'], 'live1', reason: 'the minted row keeps the WS client id');
    for (final key in ['id', 'started_at', 'created_at', 'finished_at', 'structured', 'transcript_segments']) {
      expect(conversation.containsKey(key), isTrue, reason: 'missing required wire key: $key');
    }
    expect((conversation['transcript_segments'] as List), isNotEmpty, reason: 'live-streamed segments persisted');
    expect((conversation['audio_files'] as List), hasLength(1));
    expect(conversation['recording'], isTrue);

    // A second POST has nothing new to process: benign 404.
    final again = await http.post(Uri.parse('${server.uri}/v1/conversations'), body: '{}');
    expect(again.statusCode, 404);

    // The conversation now reads back with the playback wiring.
    final conv = jsonDecode(await _get('${server.uri}/v1/conversations/live1')) as Map<String, dynamic>;
    expect(conv['recording'], isTrue);
    expect(conv['conversation_audio'], isA<Map>());
    final wav = await http.get(Uri.parse('${server.uri}/v1/sync/audio/live1/artifact'));
    expect(wav.bodyBytes.length, 44 + audio.length);
  });

  test('from-segments reuses the client session id and appends chunks', () async {
    final (server, path) = await _boot();
    final db = _openSide(path);
    Future<Map<String, dynamic>> post(List<Map<String, dynamic>> segs, {int? chunkIndex, int? chunkCount}) async {
      final payload = <String, dynamic>{'client_session_id': 'sess1', 'transcript_segments': segs};
      if (chunkIndex != null) payload['chunk_index'] = chunkIndex;
      if (chunkCount != null) payload['chunk_count'] = chunkCount;
      final res = await http.post(Uri.parse('${server.uri}/v1/conversations/from-segments'), body: jsonEncode(payload));
      expect(res.statusCode, 200, reason: res.body);
      return jsonDecode(res.body) as Map<String, dynamic>;
    }

    final first = await post(
      [
        {'text': 'a', 'is_user': true, 'start': 0.0, 'end': 2.0},
      ],
      chunkIndex: 0,
      chunkCount: 2,
    );
    expect(first['id'], 'sess1');
    final second = await post(
      [
        {'text': 'b', 'is_user': true, 'start': 2.0, 'end': 4.0},
      ],
      chunkIndex: 1,
      chunkCount: 2,
    );
    expect(second['id'], 'sess1');

    final store = ConversationStore(db);
    expect(store.segments('sess1').map((s) => s.text), ['a', 'b']);
    expect(_conversationsRowCount(db), 1, reason: 'one conversation, not one per chunk');
  });
}

Future<String> _get(String url) async {
  final res = await http.get(Uri.parse(url));
  expect(res.statusCode, 200, reason: res.body);
  return res.body;
}

/// Boots an embedded server on a temp DB with the local-diar model marked
/// downloaded (so `/v4/listen` keeps audio). Without [stt] flushes throw
/// SttException and the capture still lands in `conversation_audio`.
Future<(LocalBackendServer, String)> _boot({_TwoSegStt? stt}) async {
  final dir = Directory.systemTemp.createTempSync('xiaowo_recall_');
  addTearDown(() => dir.deleteSync(recursive: true));
  final path = '${dir.path}/test.db';
  final server = await LocalBackendServer.start(
    dbPath: path,
    localStt: stt == null ? null : {'local-stt': stt},
    localDiar: _NoopDiar(),
  );
  addTearDown(server.close);
  final res = await http.put(
    Uri.parse('${server.uri}/v1/provider/model'),
    body: jsonEncode({'id': 'local-diar', 'sizeBytes': 1}),
  );
  expect(res.statusCode, 200);
  return (server, path);
}

Future<void> _capture(
  LocalBackendServer server,
  Uint8List audio, {
  String? clientConversationId,
  bool Function()? until,
}) async {
  final q = clientConversationId == null ? '' : '&client_conversation_id=$clientConversationId';
  final channel = IOWebSocketChannel.connect(
    Uri.parse('${server.uri}/v4/listen?sample_rate=8000$q').replace(scheme: 'ws'),
  );
  await channel.ready;
  final events = <String>[];
  final completed = Completer<void>();
  channel.stream.listen((e) {
    final text = e as String;
    events.add(text);
    if (text.contains('conversation_processing_completed') && !completed.isCompleted) {
      completed.complete();
    }
  });
  channel.sink.add(audio);
  channel.sink.add(jsonEncode({'type': 'stop'}));
  await completed.future.timeout(const Duration(seconds: 10));
  await channel.sink.close();
  if (until != null) {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!until()) {
      if (DateTime.now().isAfter(deadline)) {
        fail('server end-of-capture work did not land');
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
  expect(events.where((e) => e.contains('conversation_processing_completed')), hasLength(1));
}

/// Sends one single-chunk photo over `/v4/listen`, then waits for [until].
Future<void> _photo(
  LocalBackendServer server,
  String cid,
  String data, {
  DateTime? capturedAt,
  required bool Function() until,
}) async {
  final channel = IOWebSocketChannel.connect(
    Uri.parse('${server.uri}/v4/listen?sample_rate=8000&client_conversation_id=$cid').replace(scheme: 'ws'),
  );
  await channel.ready;
  channel.sink.add(
    jsonEncode({
      'type': 'image_chunk',
      'id': 't${DateTime.now().millisecondsSinceEpoch}',
      'index': 0,
      'total': 1,
      'data': data,
      if (capturedAt != null) 'captured_at': capturedAt.millisecondsSinceEpoch,
    }),
  );
  // A lone photo waits for its contact-sheet batch; the stop the app always
  // sends at capture end flushes it now instead of after the 12s window.
  channel.sink.add(jsonEncode({'type': 'stop'}));
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!until()) {
    if (DateTime.now().isAfter(deadline)) fail('photo did not land');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  await channel.sink.close();
}

LocalDb _openSide(String path) {
  final db = LocalDb.open(path);
  addTearDown(db.close);
  return db;
}

void _seedConversation(LocalDb db, String id, {required DateTime startedAt}) {
  db.db.execute(
    'INSERT INTO conversations (id, started_at, finished_at, status, source, language) '
    "VALUES (?, ?, ?, 'completed', 'phone', 'zh')",
    [id, startedAt.toIso8601String(), DateTime.now().toIso8601String()],
  );
  db.db.execute(
    'INSERT INTO transcript_segments (conversation_id, text, start, end, speaker) '
    "VALUES (?, 'a', 0, 2, 'SPEAKER_00'), (?, 'b', 3, 5, 'SPEAKER_00')",
    [id, id],
  );
}

class _NoopDiar implements DiarSurface {
  @override
  Future<List<DiarSpan>> diarize(Uint8List pcm16, {int sampleRate = 16000}) async => const [];
}

/// Two segments per batch — the shape `/v4/listen` persists and streams.
class _TwoSegStt implements SttSurface {
  @override
  Future<SttResult> transcribePcm(
    Uint8List pcm16, {
    int sampleRate = 16000,
    int channels = 1,
    String? language,
  }) async => SttResult(
    text: 'a b',
    segments: [
      SttSegment(text: 'a', start: 0, end: 2),
      SttSegment(text: 'b', start: 3, end: 5),
    ],
  );

  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) async =>
      SttResult(text: '', segments: const []);
}

int _conversationsRowCount(LocalDb db) => db.db.select('SELECT COUNT(*) AS n FROM conversations').first['n'] as int;
