import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/provider_router.dart';
import 'package:flutter_backend/src/provider_surfaces.dart';
import 'package:flutter_backend/src/sync_local_files.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:flutter_backend/src/semantic_index.dart';
import 'package:flutter_backend/src/stt_client.dart';
import 'package:flutter_backend/src/store.dart';
import 'package:flutter_backend/src/sync_local_files.dart';
import 'package:flutter_backend/src/user_store.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// Q2 (B7 defects D-B7-1 / -4 / -5): the phone WAL upload lane
/// (`POST /v2/sync-local-files`) must, like the live finalize path:
///   - keep the decoded capture so `audio_files`/`recording` are true and
///     voiceprints have source audio (D-B7-5),
///   - diarize + auto-label speakers when `local-diar` is active (D-B7-4),
///   - index the conversation for semantic search (D-B7-1),
///   - feed the day's daily recap.

/// Mirrors the app's `wal_frame_encoder.dart`: uint32 LE length + payload.
Uint8List walFrames(List<List<int>> frames) {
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
}

Uint8List multipart(Iterable<({String filename, Uint8List bytes})> files, {String boundary = 'test-boundary'}) {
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

/// Every frame decodes to 20ms of PCM16 filled with the frame's first byte.
OpusFrameDecoder fakeOpusDecoder() => (Uint8List frame) {
  final pcm = Uint8List(640);
  pcm.fillRange(0, 640, frame.isEmpty ? 1 : frame.first);
  return pcm;
};

class _FakeStt implements SttSurface {
  List<SttSegment> segments = [
    SttSegment(text: '甲', start: 0.0, end: 1.0),
    SttSegment(text: '乙', start: 1.0, end: 2.0),
  ];

  @override
  Future<SttResult> transcribePcm(
    Uint8List pcm16, {
    int sampleRate = 16000,
    int channels = 1,
    String? language,
  }) async => SttResult(text: segments.map((s) => s.text).join(), language: 'zh', segments: segments);

  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) async => throw SttException('not used');
}

/// Two speaker clusters over the 0–2s capture.
class _FakeDiar implements DiarSurface {
  int calls = 0;

  @override
  Future<List<DiarSpan>> diarize(Uint8List pcm16, {int sampleRate = 16000}) async {
    calls++;
    return const [DiarSpan(start: 0, end: 1, speaker: 0), DiarSpan(start: 1, end: 2, speaker: 1)];
  }
}

class _FakeVoiceprint implements VoiceprintSurface {
  @override
  Future<List<double>?> embed(Uint8List pcm16, {int sampleRate = 16000}) async => [1.0, 0.0];
}

class _FakeEmbed implements EmbedSurface {
  @override
  Future<List<List<double>>> embed(List<String> texts) async => [
    for (final _ in texts) const [1.0, 0.0],
  ];
}

void main() {
  late LocalDb db;
  late Handler handler;
  late _FakeStt stt;
  late _FakeDiar diar;

  Future<Map<String, dynamic>> get(String p) async {
    final res = await handler(Request('GET', Uri.parse('http://localhost$p')));
    final text = await res.readAsString();
    return {'status': res.statusCode, 'body': text.isEmpty ? null : jsonDecode(text)};
  }

  /// Waits for the sync lane's delayed post-batch work (notes + diar + index).
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 80));

  Future<String> uploadOne(String name) async {
    final file = walFrames([
      [0xAB],
      [0xFF],
    ]);
    final req = Request(
      'POST',
      Uri.parse('http://localhost/v2/sync-local-files'),
      body: multipart([(filename: name, bytes: file)]),
      headers: {'content-type': 'multipart/form-data; boundary=test-boundary'},
    );
    final res = await handler(req);
    final body = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
    expect(res.statusCode, 202);
    final jobId = body['job_id'] as String;
    final poll = await get('/v2/sync-local-files/$jobId');
    final result = (poll['body'] as Map)['result'] as Map;
    return (result['new_memories'] as List).first as String;
  }

  void build({bool diarActive = false}) {
    final keys = ProviderKeyStore(db);
    if (diarActive) keys.setModelState('local-diar', model: 'sherpa', sizeBytes: 1);
    keys.setModelState('local-embed', model: 'bge', sizeBytes: 1);
    handler = Api(
      db,
      stt: stt,
      opusDecoderFactory: fakeOpusDecoder,
      providers: ProviderRouter(
        db,
        localDiar: diarActive ? diar : null,
        localVoiceprint: diarActive ? _FakeVoiceprint() : null,
        localEmbed: _FakeEmbed(),
      ),
    ).handler;
  }

  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
    stt = _FakeStt();
    diar = _FakeDiar();
    build();
  });

  tearDown(() => db.close());

  test('D-B7-5: the phone WAL lane keeps the capture (audio_files + recording)', () async {
    final id = await uploadOne('rec_a.bin');
    await settle();
    final conv = (await get('/v1/conversations/$id'))['body'] as Map;
    expect(conv['recording'], isTrue, reason: 'kept audio turns the player on');
    expect((conv['audio_files'] as List).length, 1, reason: 'the decode result is the kept copy');
    expect(ConversationStore(db).conversationAudio(id), isNotNull);
  });

  test('D-B7-1: the phone WAL lane indexes the conversation', () async {
    final id = await uploadOne('rec_idx.bin');
    await settle();
    final index = ConversationSemanticIndex(db);
    expect(index.chunkCount, greaterThan(0), reason: 'title + transcript are chunked');
    expect(index.keywordChunks('甲').map((h) => h.conversationId), contains(id));
  });

  test('D-B7-4: with local-diar active the phone lane labels two speakers', () async {
    build(diarActive: true);
    final id = await uploadOne('rec_diar.bin');
    await settle();
    expect(diar.calls, greaterThan(0), reason: 'the kept capture was diarized');
    final segs = ConversationStore(db).segments(id);
    expect(segs.map((s) => s.speaker).toSet(), {'SPEAKER_00', 'SPEAKER_01'});
  });

  test('plain sync with no diar card leaves labels and still indexes', () async {
    final id = await uploadOne('rec_plain.bin');
    await settle();
    expect(diar.calls, 0);
    final segs = ConversationStore(db).segments(id);
    expect(segs.every((s) => s.speaker == 'SPEAKER_00'), isTrue);
    expect(ConversationSemanticIndex(db).chunkCount, greaterThan(0));
  });

  test('daily recap counts the phone-lane conversation for its day', () async {
    final id = await uploadOne('rec_recap.bin');
    await settle();
    final day = DateTime.now().toIso8601String().substring(0, 10);
    final recap = await UserStore(db).buildDailySummary(day);
    final stats = recap['stats'] as Map;
    expect(stats['total_conversations'], greaterThanOrEqualTo(1), reason: 'the phone capture belongs to today');
    expect(id, isNotEmpty);
  });
}
