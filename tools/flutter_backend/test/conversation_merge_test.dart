import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_backend/src/conversation.dart';
import 'package:flutter_backend/src/conversation_merge.dart';
import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/provider_router.dart';
import 'package:flutter_backend/src/provider_surfaces.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:flutter_backend/src/semantic_index.dart';
import 'package:flutter_backend/src/store.dart';
import 'package:flutter_backend/src/sync_local_files.dart';
import 'package:flutter_backend/src/stt_client.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// D-B7-6 (owner decision 2026-12-10, Q3-notes): a phone recording whose
/// capture time falls within ±120 s of an existing conversation joins it
/// (upstream omi's merge rule) instead of minting its own. Both phone lanes
/// (sync upload + on-device from-segments) do this on the WAL's recording time,
/// not processing time.
const int baseEpoch = 1_752_000_000;

final Uint8List sixtySecondsWal = (() {
  final frames = <List<int>>[
    for (var i = 0; i < 3000; i++) [0xAB, 0xCD], // 3000 × 20 ms = 60 s
  ];
  final length = frames.fold<int>(0, (a, f) => a + 4 + f.length);
  final bytes = Uint8List(length);
  final data = ByteData.sublistView(bytes);
  var offset = 0;
  for (final f in frames) {
    data.setUint32(offset, f.length, Endian.little);
    offset += 4;
    bytes.setRange(offset, offset + f.length, f);
    offset += f.length;
  }
  return bytes;
})();

Uint8List multipart(Iterable<({String filename, Uint8List bytes})> files, {String boundary = 'merge-boundary'}) {
  final b = BytesBuilder();
  for (final f in files) {
    b.add(utf8.encode('--$boundary\r\n'));
    b.add(utf8.encode('content-disposition: form-data; name="files"; filename="${f.filename}"\r\n'));
    b.add(utf8.encode('content-type: application/octet-stream\r\n\r\n'));
    b.add(f.bytes);
    b.add(utf8.encode('\r\n'));
  }
  b.add(utf8.encode('--$boundary--\r\n'));
  return b.takeBytes();
}

void fakeOpusDecoder() {}

DateTime dt(int epochSeconds) => DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000, isUtc: true);

class _FakeStt implements SttSurface {
  @override
  Future<SttResult> transcribePcm(Uint8List pcm16, {int sampleRate = 16000, int channels = 1, String? language}) async {
    return SttResult(
      text: '说了点',
      language: 'zh',
      segments: [SttSegment(text: '说了点', start: 0.0, end: 1.0)],
    );
  }

  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) async => throw SttException('none');
}

class _FakeEmbed implements EmbedSurface {
  @override
  Future<List<List<double>>> embed(List<String> texts) async => [
    for (final _ in texts) [1.0, 0.0, 0.5],
  ];
}

void main() {
  late LocalDb db;
  late Handler handler;
  late ConversationStore store;
  late ConversationSemanticIndex index;

  void boot() {
    final keys = ProviderKeyStore(db);
    keys.setModelState('local-embed', model: 'bge', sizeBytes: 1);
    handler = Api(
      db,
      stt: _FakeStt(),
      opusDecoderFactory: () => (Uint8List frame) {
        final pcm = Uint8List(640);
        pcm.fillRange(0, 640, frame.isEmpty ? 1 : frame.first);
        return pcm;
      },
      providers: ProviderRouter(db, localEmbed: _FakeEmbed()),
    ).handler;
  }

  Future<void> post(String path, Object body) async {
    final res = await handler(
      Request(
        'POST',
        Uri.parse('http://localhost$path'),
        body: jsonEncode(body),
        headers: {'content-type': 'application/json'},
      ),
    );
    expect(res.statusCode, 200, reason: await res.readAsString());
  }

  Future<Map<String, dynamic>> get(String p) async {
    final res = await handler(Request('GET', Uri.parse('http://localhost$p')));
    final text = await res.readAsString();
    return {'status': res.statusCode, 'body': text.isEmpty ? null : jsonDecode(text)};
  }

  Future<String> uploadSync(String name) async {
    final res = await handler(
      Request(
        'POST',
        Uri.parse('http://localhost/v2/sync-local-files'),
        body: multipart([(filename: name, bytes: sixtySecondsWal)]),
        headers: {'content-type': 'multipart/form-data; boundary=merge-boundary'},
      ),
    );
    expect(res.statusCode, 202);
    final job = jsonDecode(await res.readAsString()) as Map;
    final jobId = job['job_id'] as String;
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final poll = await handler(Request('GET', Uri.parse('http://localhost/v2/sync-local-files/$jobId')));
    final body = jsonDecode(await poll.readAsString()) as Map;
    final result = body['result'] as Map? ?? <String, dynamic>{};
    final newList = result['new_memories'] as List? ?? const [];
    final updatedList = result['updated_memories'] as List? ?? const [];
    return ((newList.isEmpty ? updatedList : newList).first) as String;
  }

  Future<void> seedOnDevice(String id, int startEpoch, int endEpoch) async {
    await post('/v1/conversations/from-segments', {
      'client_session_id': id,
      'started_at': dt(startEpoch).toIso8601String(),
      'finished_at': dt(endEpoch).toIso8601String(),
      'transcript_segments': [
        {'text': '开头', 'is_user': false, 'start': 0, 'end': 1},
      ],
    });
  }

  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
    store = ConversationStore(db);
    index = ConversationSemanticIndex(db);
    boot();
  });
  tearDown(() => db.close());

  group('upstream merge rule (pure)', () {
    test('within ±30 s merges; 3 minutes apart does not', () {
      final a = MergeCandidate(id: 'a', startedAt: dt(baseEpoch), finishedAt: dt(baseEpoch + 60));
      // rec2 starts 30 s after rec1's end -> within the window, merges.
      expect(selectMergeTarget([a], start: dt(baseEpoch + 90), end: dt(baseEpoch + 150)), isNotNull);
      // rec2 starts 180 s after rec1's end -> beyond the ±120 s window, splits.
      expect(selectMergeTarget([a], start: dt(baseEpoch + 240), end: dt(baseEpoch + 300)), isNull);
    });

    test('a deleted conversation is never a merge target', () {
      final deleted = MergeCandidate(id: 'd', startedAt: dt(baseEpoch), finishedAt: dt(baseEpoch + 60), deleted: true);
      expect(selectMergeTarget([deleted], start: dt(baseEpoch + 5), end: dt(baseEpoch + 10)), isNull);
    });
  });

  test('walRecordingStart parses the epoch-seconds suffix', () {
    expect(walRecordingStart('audio_phone_opus_16000_1_fs60_1752000000.bin'), dt(baseEpoch));
    expect(walRecordingStart('audio_none.bin'), isNull);
  });

  test('mergeCandidates returns only the passing conversation', () {
    store.upsert(
      Conversation(
        id: 'c',
        startedAt: dt(baseEpoch),
        finishedAt: dt(baseEpoch + 60),
        status: 'completed',
        source: 'phone',
        language: 'zh',
      ),
    );
    final cands = store.mergeCandidates(dt(baseEpoch + 30), dt(baseEpoch + 90));
    expect(cands.single.id, 'c');
  });

  test('sync lane: two files within the window join one conversation; redo index/title', () async {
    // First file spans [base, base+60]. Second starts 30 s after that span ends
    // (base+90), within the ±120 s window, so it merges.
    final firstId = await uploadSync(walName(baseEpoch));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final second = await uploadSync(walName(baseEpoch + 90));
    expect(second, firstId, reason: 'the later file merges into the first conversation');
    final conv = store.get(firstId)!;
    expect(conv.transcript?.length, greaterThan(1), reason: 'both files append into one transcript');
    expect(index.chunkCount, greaterThan(0), reason: 'index covers the merged conversation');
  });

  test('sync lane: a file 3 minutes past the window mints a new conversation', () async {
    final firstId = await uploadSync(walName(baseEpoch));
    final later = await uploadSync(walName(baseEpoch + 400));
    expect(later, isNot(firstId), reason: 'beyond the ±120 s window -> a new conversation');
  });

  test('on-device lane: groups within the window stay one conversation; far apart two', () async {
    await seedOnDevice('g1', baseEpoch, baseEpoch + 60);
    await seedOnDevice('g2', baseEpoch + 120, baseEpoch + 180); // 60 s after g1's end
    expect(store.list().map((c) => c.id).toList(), ['g1'], reason: 'g2 merges into g1');
    expect(store.segments('g1').length, 2);

    await seedOnDevice('far', baseEpoch + 400, baseEpoch + 460); // >120 s after g1's span
    expect(store.get('far'), isNotNull, reason: 'a distant recording mints a new conversation');
    expect(store.segments('g1').length, 2, reason: 'and does not touch g1');
  });

  test('deleting a merged conversation clears its index and audio', () async {
    final firstId = await uploadSync(walName(baseEpoch));
    final second = await uploadSync(walName(baseEpoch + 30));
    expect(second, firstId);
    expect(index.chunkCount, greaterThan(0));
    expect(store.conversationAudio(firstId), isNotNull, reason: 'merged audio was kept');
    final res = await handler(Request('DELETE', Uri.parse('http://localhost/v1/conversations/$firstId?cascade=true')));
    expect(res.statusCode, 204);
    expect(store.get(firstId), isNull);
    expect(index.chunkCount, 0, reason: 'the merged conversation chunks die with it');
    expect(store.conversationAudio(firstId), isNull, reason: 'merged audio is removed');
  });

  test('on-device lane with audio_paths keeps a reference (audio_files + recording)', () async {
    // The phone hands the backend its WAL paths; the conversation must come up
    // with audio (`recording` true, one audio_files entry) while storing no
    // second copy — a path reference, not bytes (D-B7b-5).
    await post('/v1/conversations/from-segments', {
      'client_session_id': 'wal-lane',
      'started_at': dt(baseEpoch).toIso8601String(),
      'finished_at': dt(baseEpoch + 60).toIso8601String(),
      'audio_paths': ['/tmp/nonexistent-keep-this-test-passing-only-if-we-do-not-exist.wal'],
      'transcript_segments': [
        {'text': '说了', 'is_user': false, 'start': 0, 'end': 1},
      ],
    });
    final wire = await get('/v1/conversations/wal-lane');
    final body = wire['body'] as Map;
    expect(body['recording'], isTrue, reason: 'a referenced WAL turns the player/voiceprint source on');
    expect((body['audio_files'] as List).length, 1, reason: 'the referenced WAL is the audio artifact');
    // The row stores no raw PCM: it is a path reference (codec wal).
    final rows = store.conversationAudioRows('wal-lane');
    expect(rows, hasLength(1));
  });
}

String walName(int epochSeconds) => 'audio_phone_opus_16000_1_fs60_$epochSeconds.bin';
