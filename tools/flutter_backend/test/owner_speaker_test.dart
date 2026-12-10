import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_backend/src/conversation.dart';
import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/provider_router.dart';
import 'package:flutter_backend/src/provider_surfaces.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:flutter_backend/src/store.dart';
import 'package:flutter_backend/src/stt_client.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

/// D-B7b-1: a phone-mic segment is the owner only when its voice matches the
/// owner's stored voiceprint; with no owner print nobody is the owner, and the
/// other speakers are still voiceprinted + auto-labelled like any person. The
/// old behaviour (every phone segment `is_user=1`, plus store.dart reading
/// SPEAKER_00 back as owner) skipped the whole cluster scan, so nobody was ever
/// recognised on a later recording.

Uint8List _walFrames(List<List<int>> frames) {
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

Uint8List _multipart(String name, Uint8List bytes) {
  const boundary = 'owner-boundary';
  final b = BytesBuilder();
  b.add(utf8.encode('--$boundary\r\n'));
  b.add(utf8.encode('content-disposition: form-data; name="files"; filename="$name"\r\n'));
  b.add(utf8.encode('content-type: application/octet-stream\r\n\r\n'));
  b.add(bytes);
  b.add(utf8.encode('\r\n--$boundary--\r\n'));
  return b.takeBytes();
}

class _FakeStt implements SttSurface {
  @override
  Future<SttResult> transcribePcm(
    Uint8List pcm16, {
    int sampleRate = 16000,
    int channels = 1,
    String? language,
  }) async => SttResult(
    text: '甲乙',
    language: 'zh',
    segments: [
      SttSegment(text: '甲', start: 0.0, end: 1.0),
      SttSegment(text: '乙', start: 1.0, end: 2.0),
    ],
  );
  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) async => throw SttException('none');
}

class _FakeDiar implements DiarSurface {
  @override
  Future<List<DiarSpan>> diarize(Uint8List pcm16, {int sampleRate = 16000}) async => const [
    DiarSpan(start: 0, end: 1, speaker: 0),
    DiarSpan(start: 1, end: 2, speaker: 1),
  ];
}

class _OwnerVoice implements VoiceprintSurface {
  final List<double> embedding;
  const _OwnerVoice(this.embedding);
  @override
  Future<List<double>?> embed(Uint8List pcm16, {int sampleRate = 16000}) async => embedding;
}

class _FakeEmbed implements EmbedSurface {
  @override
  Future<List<List<double>>> embed(List<String> texts) async => [
    for (final _ in texts) [1.0, 0.5],
  ];
}

void main() {
  late LocalDb db;
  late Handler handler;
  late ConversationStore store;

  void boot({List<double>? ownerVoiceprint}) {
    final keys = ProviderKeyStore(db);
    keys.setModelState('local-diar', model: 'sherpa', sizeBytes: 1);
    keys.setModelState('local-embed', model: 'bge', sizeBytes: 1);
    handler = Api(
      db,
      ownerVoiceprint: ownerVoiceprint,
      stt: _FakeStt(),
      opusDecoderFactory: () => (Uint8List frame) {
        final pcm = Uint8List(640);
        pcm.fillRange(0, 640, frame.isEmpty ? 1 : frame.first);
        return pcm;
      },
      providers: ProviderRouter(
        db,
        localDiar: _FakeDiar(),
        localVoiceprint: const _OwnerVoice([1.0, 0.0]),
        localEmbed: _FakeEmbed(),
      ),
    ).handler;
  }

  Future<String> uploadOne(String name) async {
    final res = await handler(
      Request(
        'POST',
        Uri.parse('http://localhost/v2/sync-local-files'),
        body: _multipart(
          name,
          _walFrames([
            for (var i = 0; i < 100; i++) [0xAB + i],
          ]),
        ),
        headers: {'content-type': 'multipart/form-data; boundary=owner-boundary'},
      ),
    );
    final job = jsonDecode(await res.readAsString()) as Map;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    final poll = await handler(Request('GET', Uri.parse('http://localhost/v2/sync-local-files/${job['job_id']}')));
    final result = (jsonDecode(await poll.readAsString()) as Map)['result'] as Map;
    final newList = result['new_memories'] as List;
    expect(newList, isNotEmpty);
    return newList.first as String;
  }

  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
    store = ConversationStore(db);
  });
  tearDown(() => db.close());

  test('no owner voiceprint: no phone segment is the owner', () async {
    boot(ownerVoiceprint: null);
    final id = await uploadOne('rec_no_owner.bin');
    final segs = store.segments(id);
    expect(segs, isNotEmpty);
    expect(segs.every((s) => !s.isUser), isTrue, reason: 'no owner print means nobody is the owner');
    // The new column is authoritative and written 0 by the phone lane, so a
    // SPEAKER_00 line no longer reads back as the owner by convention.
    expect(segs.where((s) => s.speaker == 'SPEAKER_00').every((s) => !s.isUser), isTrue);
  });

  test('an owner print that matches the capture marks the speakers the owner', () async {
    // The fake owner voiceprint (cosine 0.99) matches every cluster, so they all
    // become the owner rather than being labelled a person.
    boot(ownerVoiceprint: const [1.0, 0.0]);
    final id = await uploadOne('rec_owner.bin');
    final segs = store.segments(id);
    expect(segs, isNotEmpty);
    expect(segs.every((s) => s.isUser), isTrue, reason: 'the owner voice is the owner');
  });

  test('store reads the is_user column as authoritative over SPEAKER_00', () async {
    boot(ownerVoiceprint: null);
    store.upsert(
      Conversation(
        id: 'c',
        startedAt: DateTime.now().subtract(const Duration(seconds: 5)),
        finishedAt: DateTime.now(),
        status: 'completed',
        source: 'phone',
        language: 'zh',
      ),
    );
    store.replaceSegments('c', [
      TranscriptSegment(text: 'line', isUser: false, start: 0, end: 1, speaker: 'SPEAKER_00'),
    ]);
    final segs = store.segments('c');
    expect(segs.single.isUser, isFalse, reason: 'is_user=0 wins even for SPEAKER_00');
  });

  test('migration backfills NULL is_user from the SPEAKER_00 convention', () async {
    // Insert a legacy row manually with a NULL column (pre-migration), mirroring
    // a row that only the convention tagged owner.
    store.upsert(
      Conversation(
        id: 'legacy',
        startedAt: DateTime.now().subtract(const Duration(seconds: 5)),
        finishedAt: DateTime.now(),
        status: 'completed',
        source: 'phone',
        language: 'zh',
      ),
    );
    db.db.execute(
      "INSERT INTO transcript_segments (conversation_id, text, start, end, speaker, person_id, is_user) "
      "VALUES ('legacy', 'old', 0, 1, 'SPEAKER_00', NULL, NULL)",
    );
    db.migrate(); // replay migration -> backfills the NULL to 1
    expect(store.segments('legacy').single.isUser, isTrue, reason: 'legacy SPEAKER_00 row becomes owner');
    // A legacy non-owner row (SPEAKER_01) stays non-owner.
    db.db.execute(
      "INSERT INTO transcript_segments (conversation_id, text, start, end, speaker, person_id, is_user) "
      "VALUES ('legacy', 'other', 1, 2, 'SPEAKER_01', NULL, NULL)",
    );
    db.migrate();
    final all = store.segments('legacy');
    expect(all.where((s) => s.speaker == 'SPEAKER_00').single.isUser, isTrue);
    expect(all.where((s) => s.speaker == 'SPEAKER_01').single.isUser, isFalse);
  });
}
