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

/// Deletes a conversation mid-embedding, reproducing the D-B7d-1 race: the
/// auto-label pass is awaiting the voiceprint when the user's delete lands, so
/// without a re-check the cluster write would resurrect a row for a gone row.
class _DeletingVoiceprint implements VoiceprintSurface {
  _DeletingVoiceprint(this.onEmbed);
  final void Function() onEmbed;
  @override
  Future<List<double>?> embed(Uint8List pcm16, {int sampleRate = 16000}) async {
    onEmbed();
    return [0.5, 0.1];
  }
}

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

  void boot({VoiceprintSurface? voiceprint}) {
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
      providers: ProviderRouter(db, localEmbed: _FakeEmbed(), localVoiceprint: voiceprint),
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

  Future<String> uploadSync(String name, {Map<String, dynamic>? geolocation}) async {
    final res = await handler(
      Request(
        'POST',
        Uri.parse('http://localhost/v2/sync-local-files'),
        body: multipart([(filename: name, bytes: sixtySecondsWal)]),
        headers: {
          'content-type': 'multipart/form-data; boundary=merge-boundary',
          if (geolocation != null) 'x-omi-conversation-geolocation': jsonEncode(geolocation),
        },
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

  test('walRecordingStart parses the real device name with a fractional micro tail', () {
    // B7c evidence: real K40 WAL names carry `_<epoch>.<micro>.bin`, e.g.
    // `..._fs320_1796653026.425291.bin`. The old regex required the epoch to sit
    // flush against `.bin`, so it returned null and the merge never fired
    // (D-B7c-1). The epoch is whole seconds; the micro tail is ignored.
    expect(
      walRecordingStart(
        'audio_omimobilebatchcf266998e45444afa5dd9a30a6a60ccb_opus_fs320_16000_1_fs320_1796653026.425291.bin',
      ),
      DateTime.fromMillisecondsSinceEpoch(1796653026 * 1000, isUtc: true),
    );
    expect(
      walRecordingStart(
        'audio_omimobilebatch1b4c9441a3884433849e056fbe9d95d4_opus_fs320_16000_1_fs320_1796653033.14012.bin',
      ),
      DateTime.fromMillisecondsSinceEpoch(1796653033 * 1000, isUtc: true),
    );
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

  test('sync lane: two real-device WAL names (epoch.micro) within the window merge', () async {
    // B7c D-B7c-1: the real K40 names carry a `.micro` tail, which the old
    // epoch regex never matched — captureStart was null, so every file minted
    // its own conversation and the merge never fired. On the real names the
    // epoch (whole seconds) must drive the merge: two files ~30 s apart land
    // in one conversation.
    final firstId = await uploadSync(walNameMicro(baseEpoch, 425291));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final second = await uploadSync(walNameMicro(baseEpoch + 90, 14012));
    expect(second, firstId, reason: 'the later real-device WAL merges into the first conversation');
    final conv = store.get(firstId)!;
    expect(conv.transcript?.length, greaterThan(1), reason: 'both files append into one transcript');
  });

  test('on-device lane: finished_at never trails the transcript max end', () async {
    // D-B7c-2 (remaining, B7d): the tablet's 此手机 round-1 A had finished_at
    // 137.88 s while the transcript's last segment ended at 138.72 s — the
    // client's reported finished_at ran 0.84 s short of its own segments. The
    // row must cover every segment it stores: after ingest, finished_at >=
    // started_at + max(segment end). The same holds when the client sent a
    // finished_at that is short of (or missing) the real last segment.
    // finishedAt below is 1.2 s short of the last segment's end (128.8 s).
    await post('/v1/conversations/from-segments', {
      'client_session_id': 'short-fin',
      'started_at': dt(baseEpoch).toIso8601String(),
      'finished_at': dt(baseEpoch + 128).toIso8601String(),
      'transcript_segments': [
        {'text': '开头', 'is_user': false, 'start': 0, 'end': 30},
        {'text': '结尾', 'is_user': false, 'start': 100, 'end': 129},
      ],
    });
    final conv = store.get('short-fin')!;
    final maxEnd = store.segments('short-fin').map((s) => s.end).reduce((a, b) => a > b ? a : b);
    expect(
      conv.finishedAt!.isBefore(conv.startedAt.add(Duration(milliseconds: (maxEnd * 1000).round()))),
      isFalse,
      reason: 'finished_at must not precede started_at + max(segment end)',
    );
    expect(conv.finishedAt, dt(baseEpoch + 129), reason: 'finished_at settles to the last segment end');
  });

  test('on-device lane: groups within the window stay one conversation; far apart two', () async {
    await seedOnDevice('g1', baseEpoch, baseEpoch + 60);
    await seedOnDevice('g2', baseEpoch + 120, baseEpoch + 180); // 60 s after g1's end
    expect(store.list().map((c) => c.id).toList(), ['g1'], reason: 'g2 merges into g1');
    expect(store.segments('g1').length, 2);
    // D-B7c-2: appending a later group must widen the row's bounds to the union
    // of both capture spans, or a third group just past the old finished_at
    // stops being a merge candidate (±120 s window) and the transcript's max
    // end drifts past finished_at.
    final merged = store.get('g1')!;
    expect(merged.finishedAt, dt(baseEpoch + 180), reason: 'finished_at widens to the later group');
    expect(merged.startedAt, dt(baseEpoch), reason: 'started_at keeps the earlier bound');

    await seedOnDevice('far', baseEpoch + 400, baseEpoch + 460); // >120 s after g1's span
    expect(store.get('far'), isNotNull, reason: 'a distant recording mints a new conversation');
    expect(store.segments('g1').length, 2, reason: 'and does not touch g1');
  });

  test('sync lane: ~110 s recording split across two 60 s WALs is one conversation', () async {
    // B7c D-B7c-1: a ~110 s recording (evidence: A ≈ 110 s) drains as two
    // back-to-back 60 s WAL files. On a real device those names carry the epoch
    // capture time; the second file starts ~60 s after the first, well inside
    // the ±120 s window, so both must land in ONE conversation. Before the fix
    // the micro tail made captureStart null → two conversations.
    final first = await uploadSync(walNameMicro(baseEpoch, 100000));
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final second = await uploadSync(walNameMicro(baseEpoch + 60, 900000));
    expect(second, first, reason: 'the trailing WAL of one capture joins the head WAL');
    expect(store.list().length, 1, reason: 'one recording, one conversation');
    // The joined row's bounds span both files' capture windows.
    final conv = store.get(first)!;
    expect(conv.startedAt, dt(baseEpoch), reason: 'starts at the first WAL capture time');
    expect(conv.finishedAt!.isAfter(dt(baseEpoch + 60)), isTrue, reason: 'finishes at/after the second WAL start');
  });

  test('sync lane: a 4-minute gap splits into two conversations (real-device names)', () async {
    // Evidence: C 02:40 → D 02:44 (≈4 min apart) must NOT merge, on the real
    // epoch.micro names too.
    final first = await uploadSync(walNameMicro(baseEpoch, 100000));
    final later = await uploadSync(walNameMicro(baseEpoch + 240, 200000));
    expect(later, isNot(first), reason: '4 minutes apart is beyond ±120 s -> a new conversation');
    expect(store.list().length, 2);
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

  test('on-device lane: a continuing chunk is offset, not duplicated/overlapped', () async {
    // D-B7c-6: the B7c run saw duplicate lines with overlapping times (a second
    // `The.`/`I.` round sitting on the first chunk's [0..60]). Same dialog split
    // into two 60 s groups merges into one conversation; the second group's
    // segments arrive timed relative to ITS OWN chunk, so they must be offset by
    // the first chunk's last end — not replayed verbatim on top of it.
    await seedOnDevice('dlg', baseEpoch, baseEpoch + 60);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await post('/v1/conversations/from-segments', {
      'client_session_id': 'dlg-2',
      'started_at': dt(baseEpoch + 61).toIso8601String(),
      'finished_at': dt(baseEpoch + 121).toIso8601String(),
      'transcript_segments': [
        {'text': '第二句', 'is_user': false, 'start': 0, 'end': 10},
      ],
    });
    final segs = store.segments('dlg');
    // Both groups merged into one conversation (the second starts 1 s after the
    // first ends, inside the window).
    expect(store.get('dlg-2'), isNull, reason: 'g2 merges into g1, not a second conversation');
    expect(segs, hasLength(2));
    final firstEnd = segs.first.end;
    final second = segs.last;
    expect(second.start, firstEnd, reason: 'the later chunk is offset by the prior end, not replayed at 0');
    expect(second.start, isNot(firstEnd - firstEnd), reason: 'not a duplicate at 0.0');
    expect(second.end, firstEnd + 10);
  });

  test('on-device lane: re-ingesting the same WAL file never duplicates its segments', () async {
    // D-B7d-2: the phone ondevice runner can hand the same WAL back to
    // from-segments a second time (a retry, or a re-drain after the earlier
    // conversation was deleted). The old path appended that file's segments
    // again, so a line read twice ("今天我把停在楼下那辆自行车…" showed up at two
    // offsets in the B7d A+B+C capture). Segments are deduped by their WAL
    // file's identity: a file already merged into a conversation is skipped on
    // a second upload, only new files append.
    const walPath = '/sdcard/Music/xw-test/audio_omimobilebatchX_opus_fs320_16000_1_fs320_1752000000.100000.bin';
    Future<void> upload() async {
      await post('/v1/conversations/from-segments', {
        'client_session_id': 'od-same-wal',
        'started_at': dt(baseEpoch).toIso8601String(),
        'finished_at': dt(baseEpoch + 60).toIso8601String(),
        'audio_paths': [walPath],
        'transcript_segments': [
          {'text': '今天我把停在楼下那辆自行车推去修了', 'is_user': false, 'start': 0, 'end': 30},
          {'text': '链条总是卡住还会响', 'is_user': false, 'start': 30, 'end': 60},
        ],
      });
    }

    await upload();
    expect(store.segments('od-same-wal'), hasLength(2), reason: 'first ingestion writes both lines');
    // The same file, uploaded again (a retry / re-drain), must not double them.
    await upload();
    expect(store.segments('od-same-wal'), hasLength(2), reason: 're-ingesting the same WAL adds nothing');
  });

  test('on-device lane: a second, distinct WAL still appends after a first', () async {
    // Guard: the dedupe must key on the WAL file, not swallow genuinely new
    // audio. Two different WAL names under one session both land.
    const a = '/sdcard/Music/xw-test/audio_omimobilebatchX_opus_fs320_16000_1_fs320_1752000000.100000.bin';
    const b = '/sdcard/Music/xw-test/audio_omimobilebatchX_opus_fs320_16000_1_fs320_1752000060.200000.bin';
    await post('/v1/conversations/from-segments', {
      'client_session_id': 'od-two-wals',
      'started_at': dt(baseEpoch).toIso8601String(),
      'finished_at': dt(baseEpoch + 60).toIso8601String(),
      'audio_paths': [a],
      'transcript_segments': [
        {'text': '第一段', 'is_user': false, 'start': 0, 'end': 30},
      ],
    });
    await post('/v1/conversations/from-segments', {
      'client_session_id': 'od-two-wals',
      'started_at': dt(baseEpoch + 60).toIso8601String(),
      'finished_at': dt(baseEpoch + 120).toIso8601String(),
      'audio_paths': [b],
      'transcript_segments': [
        {'text': '第二段', 'is_user': false, 'start': 0, 'end': 30},
      ],
    });
    expect(store.segments('od-two-wals'), hasLength(2), reason: 'distinct WALs both append');
  });

  test('sync lane: a delete landing mid-voiceprint leaves no orphaned cluster row', () async {
    // D-B7d-1: the tablet's deleted conversation a2589ba still had a
    // speaker_cluster_voiceprints row written AFTER its delete (updated_at
    // 09:06), because the delayed _processSyncedConversation awaited the
    // voiceprint and then wrote the cluster for a row already gone. A re-check
    // before the write skips it. The fake surface deletes the conversation
    // while embed() is awaited to reproduce the race deterministically. The
    // sync single-file id is the FNV of its WAL name.
    late bool deleted;
    deleted = false;
    final name = walNameMicro(baseEpoch, 100000);
    final cid = walConversationId(name);
    boot(
      voiceprint: _DeletingVoiceprint(() {
        deleted = true;
        ConversationStore(db).delete(cid, cascade: true);
      }),
    );
    await uploadSync(name);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(deleted, isTrue, reason: 'the delete landed during the auto-label pass');
    expect(
      db.db.select('SELECT 1 FROM speaker_cluster_voiceprints WHERE conversation_id = ?', [cid]),
      isEmpty,
      reason: 'no cluster row was written back for the deleted conversation',
    );
    expect(store.get(cid), isNull);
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

  group('D-B10-1: merging a cloud recording keeps the place', () {
    const geo = {'latitude': 30.5728, 'longitude': 104.0668, 'accuracy': 10, 'capture_source': 'last_known_position'};

    test('two placed WALs merged into one conversation keep the place', () async {
      final firstId = await uploadSync(walNameMicro(baseEpoch, 100000), geolocation: geo);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final second = await uploadSync(walNameMicro(baseEpoch + 60, 900000), geolocation: geo);
      expect(second, firstId, reason: 'the trailing WAL joins the head — one conversation');
      final conv = store.get(firstId)!;
      expect(conv.geolocation, isNotNull, reason: 'a two-WAL cloud recording keeps its place');
      expect(conv.geolocation!['latitude'], 30.5728);
      expect(conv.geolocation!['capture_source'], 'last_known_position');
    });

    test('an unplaced WAL joining a placed conversation must not wipe its place', () async {
      final firstId = await uploadSync(walNameMicro(baseEpoch, 100000), geolocation: geo);
      final placed = store.get(firstId)!;
      expect(placed.geolocation, isNotNull);
      // Second WAL carries no location header but joins within the window.
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final second = await uploadSync(walNameMicro(baseEpoch + 60, 900000));
      expect(second, firstId, reason: 'still one conversation across the two files');
      final after = store.get(firstId)!;
      expect(after.geolocation, isNotNull, reason: 'a place-less join keeps the row place');
      expect(after.geolocation!['longitude'], 104.0668);
    });

    test('an unplaced conversation adopts the joining WAL place', () async {
      final firstId = await uploadSync(walNameMicro(baseEpoch, 100000));
      expect(store.get(firstId)!.geolocation, isNull, reason: 'the first file carried no place');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final second = await uploadSync(walNameMicro(baseEpoch + 60, 900000), geolocation: geo);
      expect(second, firstId, reason: 'the placed WAL joins the unplaced conversation');
      final after = store.get(firstId)!;
      expect(after.geolocation, isNotNull, reason: 'the place arrives with the joining WAL');
      expect(after.geolocation!['latitude'], 30.5728);
    });
  });
}

String walName(int epochSeconds) => 'audio_phone_opus_16000_1_fs60_$epochSeconds.bin';

/// A real-device WAL name with the fractional microsecond tail the K40 emits
/// after the epoch (B7c evidence), so the sync-merge path is exercised on the
/// exact names that previously broke it (D-B7c-1).
String walNameMicro(int epochSeconds, int micro) =>
    'audio_omimobilebatchcf266998e45444afa5dd9a30a6a60ccb_opus_fs320_16000_1_fs320_$epochSeconds.$micro.bin';
