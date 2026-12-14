import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/provider_router.dart';
import 'package:flutter_backend/src/provider_settings.dart';
import 'package:flutter_backend/src/provider_surfaces.dart';
import 'package:flutter_backend/src/router.dart';
import 'package:flutter_backend/src/stt_client.dart';
import 'package:flutter_backend/src/sync_local_files.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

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

class _FakeStt implements SttSurface {
  _FakeStt();

  /// Transcript the next call returns; the gate reads `text`, the
  /// conversation gets [segments].
  String text = '甲乙';
  List<SttSegment> segments = [
    SttSegment(text: '甲', start: 0.0, end: 1.0),
    SttSegment(text: '乙', start: 1.0, end: 2.0, speaker: '00'),
  ];

  /// When set, every call fails the way a missing on-device model does.
  SttException? failure;
  final List<Uint8List> seenPcm = [];

  @override
  Future<SttResult> transcribePcm(Uint8List pcm16, {int sampleRate = 16000, int channels = 1, String? language}) async {
    seenPcm.add(pcm16);
    if (failure != null) throw failure!;
    return SttResult(text: text, language: 'zh', segments: segments);
  }

  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) async => throw SttException('not used');
}

/// A chain surface for the M8b tests: answers [text] ('' for an empty reply) and
/// can throw on the [errorOn]-th 1-indexed hop.
class _ChainStt implements SttSurface {
  _ChainStt();
  String text = '甲';
  int errorOn = 0;
  int _calls = 0;

  @override
  Future<SttResult> transcribePcm(Uint8List pcm16, {int sampleRate = 16000, int channels = 1, String? language}) async {
    _calls++;
    if (_calls == errorOn) throw SttException('hop $_calls failed');
    return SttResult(
      text: text,
      language: 'zh',
      segments: text.isEmpty ? const [] : [SttSegment(text: text, start: 0, end: 1)],
    );
  }

  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) async =>
      SttResult(text: '', segments: const []);
}

/// Fake opus: every frame decodes to 20ms of PCM16 filled with the frame's
/// first byte, so tests can assert decode order over binary payloads.
OpusFrameDecoder fakeOpusDecoder() {
  return (Uint8List frame) {
    final pcm = Uint8List(640);
    pcm.fillRange(0, 640, frame.isEmpty ? 0 : frame.first);
    return pcm;
  };
}

void main() {
  late LocalDb db;
  late Handler handler;
  late _FakeStt stt;

  Future<Map<String, dynamic>> sendRaw(
    String method,
    String path,
    Uint8List body,
    String contentType, {
    Map<String, String> headers = const {},
  }) async {
    final req = Request(
      method,
      Uri.parse('http://localhost$path'),
      body: body,
      headers: {'content-type': contentType, ...headers},
    );
    final res = await handler(req);
    final text = await res.readAsString();
    return {'status': res.statusCode, 'body': text.isEmpty ? null : jsonDecode(text)};
  }

  Future<Map<String, dynamic>> sendJson(String method, String path, Object? body) async {
    final req = Request(
      method,
      Uri.parse('http://localhost$path'),
      body: jsonEncode(body),
      headers: {'content-type': 'application/json'},
    );
    final res = await handler(req);
    final text = await res.readAsString();
    return {'status': res.statusCode, 'body': text.isEmpty ? null : jsonDecode(text)};
  }

  setUp(() async {
    db = LocalDb.inMemory();
    await db.migrate();
    stt = _FakeStt();
    handler = Api(db, stt: stt, opusDecoderFactory: fakeOpusDecoder).handler;
  });

  tearDown(() => db.close());

  test('multipart parse: two files, binary payload with 0x00/0xFF', () {
    final a = Uint8List.fromList([0x00, 0x01, 0xFF, 0xFE, 0x00, 0x7F]);
    final b = Uint8List.fromList([0xFF, 0xFF, 0x00, 0x10, 0x20]);
    final files = parseMultipartFiles(
      multipart([(filename: 'wal_a.bin', bytes: a), (filename: 'wal_b.bin', bytes: b)]),
      'multipart/form-data; boundary=test-boundary',
    );
    expect(files.map((f) => f.filename), ['wal_a.bin', 'wal_b.bin']);
    expect(files[0].bytes, a);
    expect(files[1].bytes, b);
  });

  test('multipart parse rejects a non-multipart body', () {
    expect(() => parseMultipartFiles(Uint8List(0), 'application/octet-stream'), throwsFormatException);
  });

  test('framed WAL decode round-trips and rejects truncation', () {
    final frames = [
      [0x00, 0xFF, 0x10],
      <int>[],
      [0xAB, 0xCD],
    ];
    final decoded = parseWalFrames(walFrames(frames));
    expect(decoded.length, 3);
    expect(decoded[0], [0x00, 0xFF, 0x10]);
    expect(decoded[1], isEmpty);
    expect(decoded[2], [0xAB, 0xCD]);

    expect(() => parseWalFrames(Uint8List.fromList([0x03, 0x00, 0x00])), throwsFormatException);
    expect(() => parseWalFrames(Uint8List.fromList([0x02, 0x00, 0x00, 0x00, 0xAA])), throwsFormatException);
  });

  test('upload decodes opus frames to PCM in order and mints a conversation', () async {
    final fileA = walFrames([
      [0xAB],
      [0xFF, 0x00],
    ]);
    final fileB = walFrames([
      [0x0C],
    ]);
    final res = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([(filename: 'wal_a.bin', bytes: fileA), (filename: 'wal_b.bin', bytes: fileB)]),
      'multipart/form-data; boundary=test-boundary',
    );
    expect(res['status'], 202);
    final start = res['body'] as Map;
    expect(start['job_id'], startsWith('sync-'));
    expect(start['status'], 'queued');
    expect(start['total_files'], 2);
    expect(start['total_segments'], 4);

    // PCM concat order: file A frame1(0xAB) then frame2(0xFF), file B 0x0C.
    expect(stt.seenPcm.first[0], 0xAB);
    expect(stt.seenPcm.first[639], 0xAB);
    expect(stt.seenPcm.first[640], 0xFF);
    expect(stt.seenPcm.first[1279], 0xFF);
    expect(stt.seenPcm.last.length, 640);

    final jobId = start['job_id'] as String;
    final poll = await sendJson('GET', '/v2/sync-local-files/$jobId', null);
    expect(poll['status'], 200);
    final status = poll['body'] as Map;
    expect(status['job_id'], jobId);
    expect(status['status'], 'completed');
    expect(status['total_segments'], 4);
    expect(status['successful_segments'], 4);
    expect(status['failed_segments'], 0);
    final result = status['result'] as Map;
    expect((result['new_memories'] as List).length, 2);
    expect(result['updated_memories'], isEmpty);
    expect(result['errors'], isEmpty);

    for (final id in result['new_memories'] as List) {
      final conv = await sendJson('GET', '/v1/conversations/$id', null);
      expect(conv['status'], 200);
      final segs = (conv['body'] as Map)['transcript_segments'] as List;
      expect(segs.length, 2);
      expect((segs.first as Map)['text'], '甲');
      expect((segs.last as Map)['speaker'], '00');
      expect((conv['body'] as Map)['source'], 'phone');
    }

    // One conversation per file, both derived from distinct WAL filenames.
    final ids = (result['new_memories'] as List).toSet();
    expect(ids.length, 2);
    expect(walConversationId('wal_a.bin') == walConversationId('wal_b.bin'), isFalse);

    // Unknown job ids are 404, not 500.
    expect((await sendJson('GET', '/v2/sync-local-files/sync-nope', null))['status'], 404);
  });

  test('an explicit conversation_id continues one conversation across files', () async {
    // Each frame decodes to 640 bytes = 0.02 s, so 100 frames = 2 s of audio,
    // matching the 2 s fake transcript (0→1, 1→2). Keeping the audio as long as
    // the transcript is what makes "B's line follows A's, no overlap" meaningful
    // (M10-notes5 §3): a 2 s transcript over 0.02 s of audio would overlap.
    final fileA = walFrames(List.generate(100, (_) => [0x11]));
    final fileB = walFrames(List.generate(100, (_) => [0x22]));
    final res = await sendRaw(
      'POST',
      '/v2/sync-local-files?conversation_id=conv-1',
      multipart([(filename: 'wal_a.bin', bytes: fileA), (filename: 'wal_b.bin', bytes: fileB)]),
      'multipart/form-data; boundary=test-boundary',
    );
    expect(res['status'], 202);
    final jobId = ((res['body'] as Map)['job_id']) as String;
    final poll = (await sendJson('GET', '/v2/sync-local-files/$jobId', null))['body'] as Map;
    expect((poll['result'] as Map)['new_memories'], ['conv-1']);

    final conv = (await sendJson('GET', '/v1/conversations/conv-1', null))['body'] as Map;
    final segs = conv['transcript_segments'] as List;
    expect(segs.length, 4);
    // (M10-notes6 §3) 100 frames = 2 s of audio per file, exactly the fake
    // transcript's length, so the values equal the old ones: B's segments
    // continue at the 2 s boundary (segments() sorts by start).
    expect((segs[2] as Map)['start'], 2.0);
    expect((segs[3] as Map)['end'], 4.0);
    // Sorted by start, every line begins at or after the previous line's end —
    // no overlap between chunks.
    final ordered = [...segs]..sort((a, b) => ((a as Map)['start'] as num).compareTo((b as Map)['start'] as num));
    for (var i = 1; i < ordered.length; i++) {
      final prevEnd = (ordered[i - 1] as Map)['end'] as num;
      final curStart = (ordered[i] as Map)['start'] as num;
      expect(curStart, greaterThanOrEqualTo(prevEnd - 1e-6), reason: 'line $i overlaps the previous line');
    }

    // A second upload under the same id appends instead of minting.
    final more = await sendRaw(
      'POST',
      '/v2/sync-local-files?conversation_id=conv-1',
      multipart([
        (filename: 'wal_c.bin', bytes: walFrames(List.generate(100, (_) => [0x33]))),
      ]),
      'multipart/form-data; boundary=test-boundary',
    );
    final jobId2 = ((more['body'] as Map)['job_id']) as String;
    final poll2 = (await sendJson('GET', '/v2/sync-local-files/$jobId2', null))['body'] as Map;
    expect((poll2['result'] as Map)['updated_memories'], ['conv-1']);
    expect((poll2['result'] as Map)['new_memories'], isEmpty);
    final conv2 = (await sendJson('GET', '/v1/conversations/conv-1', null))['body'] as Map;
    expect((conv2['transcript_segments'] as List).length, 6);
    // File C (2 s of audio) follows B: its last line starts at 5.0 (4 s of prior
    // audio + C's 1 s fake offset), ends at 6.0.
    expect(((conv2['transcript_segments'] as List).last as Map)['start'], 5.0);
    expect(((conv2['transcript_segments'] as List).last as Map)['end'], 6.0);
  });

  test('a corrupt WAL file is counted into errors and the batch reports partial failure', () async {
    final good = walFrames([
      [0x55],
    ]);
    final corrupt = Uint8List.fromList([0x0A, 0x00, 0x00, 0x00, 0x01, 0x02]); // truncated payload
    final res = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([(filename: 'good.bin', bytes: good), (filename: 'corrupt.bin', bytes: corrupt)]),
      'multipart/form-data; boundary=test-boundary',
    );
    expect(res['status'], 202);
    final jobId = ((res['body'] as Map)['job_id']) as String;
    final poll = (await sendJson('GET', '/v2/sync-local-files/$jobId', null))['body'] as Map;
    // The client retries a partial failure and keeps its WAL; a `completed`
    // here would mark the corrupt file synced and lose it silently.
    expect(poll['status'], 'partial_failure');
    expect(poll['failed_segments'], 1);
    expect(poll['successful_segments'], 2, reason: 'the good file landed both its segments');
    expect(poll['reason_code'], isNull);
    final result = poll['result'] as Map;
    expect(result['failed_segments'], 1);
    expect((result['errors'] as List).length, 1);
    expect((result['errors'] as List).first, contains('corrupt.bin'));
    expect(result['total_segments'], 2); // the good file still landed
    expect((result['new_memories'] as List).length, 1);

    // A batch that is entirely torn input is a permanent input failure, so
    // the client stops re-sending it instead of burning retries.
    final res2 = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([(filename: 'corrupt.bin', bytes: corrupt)]),
      'multipart/form-data; boundary=test-boundary',
    );
    final jobId2 = ((res2['body'] as Map)['job_id']) as String;
    final poll2 = (await sendJson('GET', '/v2/sync-local-files/$jobId2', null))['body'] as Map;
    expect(poll2['status'], 'failed');
    expect(poll2['reason_code'], 'sync_invalid_audio');
  });

  test('a missing STT channel fails the job as retryable, never completed', () async {
    stt.failure = SttException('sensevoice model not downloaded');
    final res = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([
        (
          filename: 'wal_a.bin',
          bytes: walFrames([
            [0x55],
          ]),
        ),
      ]),
      'multipart/form-data; boundary=test-boundary',
    );
    expect(res['status'], 202);
    final jobId = ((res['body'] as Map)['job_id']) as String;
    final poll = (await sendJson('GET', '/v2/sync-local-files/$jobId', null))['body'] as Map;
    expect(poll['status'], 'failed');
    expect(poll['reason_code'], 'stt_unavailable');
    expect(poll['failed_segments'], 1);
    expect((poll['result'] as Map)['new_memories'], isEmpty);
  });

  test('silence never reaches STT and never mints a conversation', () async {
    final res = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([
        (filename: 'quiet.bin', bytes: walFrames([List.filled(40, 0x00), List.filled(40, 0x00)])),
      ]),
      'multipart/form-data; boundary=test-boundary',
    );
    expect(res['status'], 202);
    final jobId = ((res['body'] as Map)['job_id']) as String;
    final poll = (await sendJson('GET', '/v2/sync-local-files/$jobId', null))['body'] as Map;
    expect(poll['status'], 'completed');
    expect(poll['skipped_silence'], 1);
    expect(poll['failed_segments'], 0);
    expect(poll['successful_segments'], 1, reason: 'a handled file is complete, not pending');
    expect((poll['result'] as Map)['new_memories'], isEmpty);
    expect(stt.seenPcm, isEmpty, reason: 'STT is skipped outright for silence');
    expect((await sendJson('GET', '/v1/conversations', null))['body'], isEmpty);
  });

  test('a filler-shaped transcript over room noise is dropped, over speech level kept', () async {
    // 0x0202 = 514 < kNoiseFloorMeanAbs (700): room level.
    stt.text = '我。';
    stt.segments = [SttSegment(text: '我', start: 0.0, end: 1.0)];
    final quiet = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([
        (
          filename: 'noise.bin',
          bytes: walFrames([
            [0x02],
          ]),
        ),
      ]),
      'multipart/form-data; boundary=test-boundary',
    );
    final quietPoll =
        (await sendJson('GET', '/v2/sync-local-files/${((quiet['body'] as Map)['job_id'])}', null))['body'] as Map;
    expect(quietPoll['skipped_silence'], 1);
    expect((quietPoll['result'] as Map)['new_memories'], isEmpty);

    // 0x5555 = 21845: someone actually said it.
    final loud = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([
        (
          filename: 'speech.bin',
          bytes: walFrames([
            [0x55],
          ]),
        ),
      ]),
      'multipart/form-data; boundary=test-boundary',
    );
    final loudPoll =
        (await sendJson('GET', '/v2/sync-local-files/${((loud['body'] as Map)['job_id'])}', null))['body'] as Map;
    expect(loudPoll['skipped_silence'], 0);
    expect((loudPoll['result'] as Map)['new_memories'], hasLength(1));
  });

  test('punctuation-only transcript is skipped even over speech-level audio', () async {
    // Speech-level (0x55 = 21845 > the filler floor), but SenseVoice returned
    // only a period for a silent window: no words means no conversation.
    stt.text = '。';
    stt.segments = [SttSegment(text: '。', start: 0.0, end: 1.0)];
    final res = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([
        (
          filename: 'punct-only.bin',
          bytes: walFrames([
            [0x55],
          ]),
        ),
      ]),
      'multipart/form-data; boundary=test-boundary',
    );
    final poll =
        (await sendJson('GET', '/v2/sync-local-files/${((res['body'] as Map)['job_id'])}', null))['body'] as Map;
    expect(poll['skipped_silence'], 1);
    expect((poll['result'] as Map)['new_memories'], isEmpty);
    expect(stt.seenPcm, hasLength(1), reason: 'STT ran (not silence); the words gate drops the result');
    expect((await sendJson('GET', '/v1/conversations', null))['body'], isEmpty);
  });

  group('D-B10-2 skipped_details records which drop gate fired', () {
    // 50 fake-opus frames decode to 50 × 640 B = 32 000 B = one second of
    // 16 kHz PCM16. The fake fills every sample with the frame's first byte,
    // so 0x00 → meanAbs 0, 0x02 → 0x0202 = 514 (room level), 0x55 →
    // 0x5555 = 21845 (speech level).
    Uint8List oneSecondOf(int byte) => walFrames(List.generate(50, (_) => [byte]));

    Future<Map> uploadAndPoll(String filename, Uint8List bytes) async {
      final res = await sendRaw(
        'POST',
        '/v2/sync-local-files',
        multipart([(filename: filename, bytes: bytes)]),
        'multipart/form-data; boundary=test-boundary',
      );
      expect(res['status'], 202);
      return (await sendJson('GET', '/v2/sync-local-files/${((res['body'] as Map)['job_id'])}', null))['body'] as Map;
    }

    Map<String, Object> onlyDetail(Map poll) {
      final details = poll['skipped_details'] as List;
      expect(details, hasLength(1), reason: 'one dropped WAL → one record');
      return (details.single as Map).cast<String, Object>();
    }

    test('silent_energy', () async {
      final poll = await uploadAndPoll('drop-silent.bin', oneSecondOf(0x00));
      final record = onlyDetail(poll);
      expect(record['check'], 'silent_energy');
      expect(record['file'], 'drop-silent.bin');
      expect(record['seconds'], 1);
      expect(record['mean_abs'], 0);
      expect(record['loudest_second_mean_abs'], 0);
      expect(record['text_chars'], 0, reason: 'STT never ran');
      expect(stt.seenPcm, isEmpty);
      expect(poll['skipped_silence'], 1, reason: 'the old field still counts it');
    });

    test('empty_text', () async {
      stt.text = '';
      stt.segments = const [];
      final poll = await uploadAndPoll('drop-empty.bin', oneSecondOf(0x55));
      final record = onlyDetail(poll);
      expect(record['check'], 'empty_text');
      expect(record['file'], 'drop-empty.bin');
      expect(record['seconds'], 1);
      expect(record['mean_abs'], 21845);
      expect(record['loudest_second_mean_abs'], 21845);
      expect(record['text_chars'], 0);
      expect(record.values.whereType<String>(), everyElement(isNot(contains('听'))), reason: 'no transcript content');
    });

    test('no_words', () async {
      stt.text = '。';
      stt.segments = [SttSegment(text: '。', start: 0.0, end: 1.0)];
      final poll = await uploadAndPoll('drop-nowords.bin', oneSecondOf(0x55));
      final record = onlyDetail(poll);
      expect(record['check'], 'no_words');
      expect(record['text_chars'], 1);
      expect(record['mean_abs'], 21845);
      expect(record.values.whereType<String>(), everyElement(isNot(contains('。'))), reason: 'no transcript content');
    });

    test('noise_hallucination', () async {
      stt.text = '我。';
      stt.segments = [SttSegment(text: '我', start: 0.0, end: 1.0)];
      final poll = await uploadAndPoll('drop-noise.bin', oneSecondOf(0x02));
      final record = onlyDetail(poll);
      expect(record['check'], 'noise_hallucination');
      expect(record['text_chars'], 2);
      expect(record['mean_abs'], 514);
      expect(record['loudest_second_mean_abs'], 514);
      expect(record.values.whereType<String>(), everyElement(isNot(contains('我'))), reason: 'no transcript content');
    });

    test('a kept WAL has no skipped_details entry', () async {
      final poll = await uploadAndPoll('drop-kept.bin', oneSecondOf(0x55));
      expect(poll['skipped_details'], isEmpty);
      expect(poll['skipped_silence'], 0);
    });
  });

  group('M8b stt_calls records every recognizer hop', () {
    Uint8List oneSecondOf(int byte) => walFrames(List.generate(50, (_) => [byte]));

    // A chain surface that answers text/empty and can throw on a chosen hop.
    test('a route with a real chain records one entry per WAL hop', () async {
      final db2 = LocalDb.inMemory();
      await db2.migrate();
      addTearDown(db2.close);
      final chain = _ChainStt();
      final router = ProviderRouter(db2, localStt: {'local-asr-system': chain, 'local-sensevoice': chain});
      router.keys.setModelState('local-sensevoice', model: 'int8', sizeBytes: 239);
      router.save(
        router.settings.copyWith(
          routing: ProviderRouting(
            asr: RouteChain(primary: 'local-asr-system', fallbacks: ['local-sensevoice']),
            tts: RouteChain(primary: 'local-tts'),
            realtime: RouteChain(),
            llm: RouteChain(),
          ),
        ),
      );
      final handler2 = Api(db2, opusDecoderFactory: fakeOpusDecoder, providers: router).handler;
      final res = await handler2(
        Request(
          'POST',
          Uri.parse('http://localhost/v2/sync-local-files'),
          body: multipart([(filename: 'chain-a.bin', bytes: oneSecondOf(0x55))]),
          headers: {'content-type': 'multipart/form-data; boundary=test-boundary'},
        ),
      );
      final start = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      final poll = await handler2(Request('GET', Uri.parse('http://localhost/v2/sync-local-files/${start['job_id']}')));
      final status = jsonDecode(await poll.readAsString()) as Map<String, dynamic>;

      final calls = (status['stt_calls'] as List).cast<Map<String, Object?>>();
      expect(calls.length, 1, reason: 'the first working hop answered, so one entry');
      final rec = calls.single;
      expect(rec['route'], 'cloud');
      expect(rec['file'], 'chain-a.bin');
      // D-B12-3 乙: the sync upload skips the system recognizer, so the first
      // hop is the primary local model (local-sensevoice), not local-asr-system.
      expect(rec['engine'], 'local-sensevoice');
      expect(rec['seconds'], 1);
      expect(rec['result'], 'text');
      expect(rec['chars'], 1);
      expect(jsonEncode(rec), isNot(contains(chain.text)), reason: 'no transcript text in the record');
    });

    test('an empty reply records empty and a thrown hop records error + class', () async {
      // D-B12-3 乙 (owner 2026-12-12): the sync upload skips the system
      // recognizer, so an injected local-sensevoice surface is what answers.
      final db3 = LocalDb.inMemory();
      await db3.migrate();
      addTearDown(db3.close);
      final empty = _ChainStt()..text = '';
      final router = ProviderRouter(db3, localStt: {'local-sensevoice': empty});
      router.keys.setModelState('local-sensevoice', model: 'int8', sizeBytes: 239);
      router.save(
        router.settings.copyWith(
          routing: ProviderRouting(
            asr: RouteChain(primary: 'local-asr-system', fallbacks: ['local-sensevoice']),
            tts: RouteChain(primary: 'local-tts'),
            realtime: RouteChain(),
            llm: RouteChain(),
          ),
        ),
      );
      final handler3 = Api(db3, opusDecoderFactory: fakeOpusDecoder, providers: router).handler;
      final res = await handler3(
        Request(
          'POST',
          Uri.parse('http://localhost/v2/sync-local-files'),
          body: multipart([(filename: 'e.bin', bytes: oneSecondOf(0x55))]),
          headers: {'content-type': 'multipart/form-data; boundary=test-boundary'},
        ),
      );
      final start = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      final poll = await handler3(Request('GET', Uri.parse('http://localhost/v2/sync-local-files/${start['job_id']}')));
      final status = jsonDecode(await poll.readAsString()) as Map<String, dynamic>;
      final calls = (status['stt_calls'] as List).cast<Map<String, Object?>>();
      expect(calls, hasLength(1));
      expect(calls.single['result'], 'empty');
      expect(calls.single['chars'], 0);
    });

    test('a failing first hop falls through: error for it, text for the working hop', () async {
      // D-B12-3 乙: the sync upload starts at the local model; a failing
      // local-sensevoice hop falls through to the next local fallback.
      final db4 = LocalDb.inMemory();
      await db4.migrate();
      addTearDown(db4.close);
      final bad = _ChainStt()..errorOn = 1;
      final ok = _ChainStt();
      final router = ProviderRouter(db4, localStt: {'local-sensevoice': bad, 'local-whisper': ok});
      router.keys.setModelState('local-sensevoice', model: 'int8', sizeBytes: 239);
      router.keys.setModelState('local-whisper', model: 'tiny', sizeBytes: 1);
      router.save(
        router.settings.copyWith(
          routing: ProviderRouting(
            asr: RouteChain(primary: 'local-sensevoice', fallbacks: ['local-whisper']),
            tts: RouteChain(primary: 'local-tts'),
            realtime: RouteChain(),
            llm: RouteChain(),
          ),
        ),
      );
      final handler4 = Api(db4, opusDecoderFactory: fakeOpusDecoder, providers: router).handler;
      final res = await handler4(
        Request(
          'POST',
          Uri.parse('http://localhost/v2/sync-local-files'),
          body: multipart([(filename: 'fall.bin', bytes: oneSecondOf(0x55))]),
          headers: {'content-type': 'multipart/form-data; boundary=test-boundary'},
        ),
      );
      final start = jsonDecode(await res.readAsString()) as Map<String, dynamic>;
      final poll = await handler4(Request('GET', Uri.parse('http://localhost/v2/sync-local-files/${start['job_id']}')));
      final status = jsonDecode(await poll.readAsString()) as Map<String, dynamic>;

      final calls = (status['stt_calls'] as List).cast<Map<String, Object?>>();
      expect(status['status'], 'completed');
      expect(calls.length, 2);
      expect(calls[0]['engine'], 'local-sensevoice');
      expect(calls[0]['result'], 'error');
      expect(calls[0]['error_type'], 'SttException');
      expect(calls[1]['engine'], 'local-whisper');
      expect(calls[1]['result'], 'text');
    });
  });

  test('a re-sent file is recognised by name and skipped, never duplicated', () async {
    final file = walFrames([
      [0x33],
    ]);
    Future<Map> upload() async {
      final res = await sendRaw(
        'POST',
        '/v2/sync-local-files',
        multipart([(filename: 'wal_retry.bin', bytes: file)]),
        'multipart/form-data; boundary=test-boundary',
      );
      return (await sendJson('GET', '/v2/sync-local-files/${((res['body'] as Map)['job_id'])}', null))['body'] as Map;
    }

    final first = await upload();
    final conversationId = ((first['result'] as Map)['new_memories'] as List).single as String;
    expect(
      ((await sendJson('GET', '/v1/conversations/$conversationId', null))['body'] as Map)['transcript_segments'],
      hasLength(2),
    );

    // The client retries a batch whose sibling failed; this file comes again.
    final again = await upload();
    expect(again['status'], 'completed');
    expect(again['duplicate_segments'], 1);
    expect((again['result'] as Map)['new_memories'], isEmpty);
    expect((again['result'] as Map)['updated_memories'], isEmpty);
    expect(stt.seenPcm, hasLength(1), reason: 'a duplicate is not transcribed a second time');
    final body = (await sendJson('GET', '/v1/conversations/$conversationId', null))['body'] as Map;
    expect(body['transcript_segments'], hasLength(2), reason: 'the transcript is not appended to itself');

    // Once the user deletes it, a re-sent file may be transcribed again.
    await sendJson('DELETE', '/v1/conversations/$conversationId', null);
    final afterDelete = await upload();
    expect((afterDelete['result'] as Map)['new_memories'], [conversationId]);
  });

  test('a synced conversation is home_step ready on get and list, before any notes', () async {
    final res = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([
        (
          filename: 'wal_home.bin',
          bytes: walFrames([
            [0x44],
          ]),
        ),
      ]),
      'multipart/form-data; boundary=test-boundary',
    );
    final jobId = ((res['body'] as Map)['job_id']) as String;
    final poll = (await sendJson('GET', '/v2/sync-local-files/$jobId', null))['body'] as Map;
    final id = ((poll['result'] as Map)['new_memories'] as List).single as String;

    final got = (await sendJson('GET', '/v1/conversations/$id', null))['body'] as Map;
    expect(got['title'], isNull, reason: 'no LLM card: no title to show');
    expect(got['home_step'], 'ready');

    final list = (await sendJson('GET', '/v1/conversations?limit=50', null))['body'] as List;
    expect((list.first as Map)['home_step'], 'ready', reason: 'the list read omits transcripts yet still knows');
  });

  test('energy and hallucination shape: pure rules', () {
    Uint8List pcmOf(List<int> samples) {
      final bytes = Uint8List(samples.length * 2);
      final data = ByteData.sublistView(bytes);
      for (var i = 0; i < samples.length; i++) {
        data.setInt16(i * 2, samples[i], Endian.little);
      }
      return bytes;
    }

    final silent = measurePcm16Energy(pcmOf(List.filled(16000, 0)));
    expect(silent.meanAbs, 0);
    expect(isSilentEnergy(silent), isTrue);

    // A muted mic's noise floor: -46 dBFS ≈ 164 RMS, ~130 mean |sample|.
    final muted = measurePcm16Energy(pcmOf(List.filled(16000, 130)));
    expect(muted.meanAbs, 130);
    expect(isSilentEnergy(muted), isTrue);

    final speech = measurePcm16Energy(pcmOf(List.filled(16000, 4000)));
    expect(speech.meanAbs, 4000);
    expect(speech.loudestSecondMeanAbs, 4000);
    expect(isSilentEnergy(speech), isFalse);

    // Loudest-second rule: a click in otherwise dead audio is not speech level.
    final click = measurePcm16Energy(pcmOf([for (var i = 0; i < 16000; i++) i < 80 ? 600 : 0]));
    expect(click.meanAbs, 3);
    expect(click.loudestSecondMeanAbs, 3);
    expect(isSilentEnergy(click), isTrue);

    for (final noise in ['.', '。', 'Yeah.', 'The.', '我。', '嗯嗯。', 'Umm,', '', 'oh', 'no', 'a', '呃。']) {
      expect(isHallucinationShaped(noise), isTrue, reason: '"$noise" is noise-shaped');
    }
    for (final real in ['今天下午三点开会。', 'Hello world', '好的谢谢', 'Turn left here', 'See you tomorrow', '是的是的']) {
      expect(isHallucinationShaped(real), isFalse, reason: '"$real" is an utterance');
    }

    expect(isNoiseHallucination(muted, '我。'), isTrue);
    expect(isNoiseHallucination(speech, '我。'), isFalse, reason: 'a said word is kept even when short');
    expect(isNoiseHallucination(speech, '今天下午三点开会。'), isFalse);

    expect(syncFailureReasonCode([SyncFileFailure.sttUnavailable]), 'stt_unavailable');
    expect(syncFailureReasonCode([SyncFileFailure.invalidInput]), 'sync_invalid_audio');
    expect(syncFailureReasonCode([SyncFileFailure.sttUnavailable, SyncFileFailure.other]), 'sync_failed');
    expect(syncFailureReasonCode([]), 'sync_failed');
  });

  test('a capture manifest joins the conversation by filename', () async {
    await sendJson('POST', '/v2/sync-capture-manifest', {
      'conversation_id': 'manifest-conv',
      'files': [
        {'name': 'wal_a.bin', 'sha256': 'x'},
      ],
    });
    final res = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([
        (
          filename: 'wal_a.bin',
          bytes: walFrames([
            [0x77],
          ]),
        ),
      ]),
      'multipart/form-data; boundary=test-boundary',
    );
    expect(res['status'], 202);
    final jobId = ((res['body'] as Map)['job_id']) as String;
    final poll = (await sendJson('GET', '/v2/sync-local-files/$jobId', null))['body'] as Map;
    expect((poll['result'] as Map)['new_memories'], ['manifest-conv']);
  });

  test('the upload geolocation header is stored on the conversation and read back', () async {
    final res = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([
        (
          filename: 'wal_a.bin',
          bytes: walFrames([
            [0xAB],
          ]),
        ),
      ]),
      'multipart/form-data; boundary=test-boundary',
      headers: {
        'x-omi-conversation-geolocation': jsonEncode({
          'latitude': 30.5728,
          'longitude': 104.0668,
          'accuracy': 10,
          'captured_at': '2026-12-11T10:00:00.000Z',
          'capture_source': 'current_position',
        }),
      },
    );
    expect(res['status'], 202);
    final jobId = ((res['body'] as Map)['job_id']) as String;
    final poll = (await sendJson('GET', '/v2/sync-local-files/$jobId', null))['body'] as Map;
    final id = ((poll['result'] as Map)['new_memories'] as List).first;
    final conv = (await sendJson('GET', '/v1/conversations/$id', null))['body'] as Map;
    final geo = conv['geolocation'] as Map;
    expect(geo['latitude'], 30.5728);
    expect(geo['longitude'], 104.0668);
    expect(geo['capture_source'], 'current_position');
  });

  test('an upload without a location stores an empty geolocation', () async {
    final res = await sendRaw(
      'POST',
      '/v2/sync-local-files',
      multipart([
        (
          filename: 'wal_a.bin',
          bytes: walFrames([
            [0xCD],
          ]),
        ),
      ]),
      'multipart/form-data; boundary=test-boundary',
    );
    expect(res['status'], 202);
    final jobId = ((res['body'] as Map)['job_id']) as String;
    final poll = (await sendJson('GET', '/v2/sync-local-files/$jobId', null))['body'] as Map;
    final id = ((poll['result'] as Map)['new_memories'] as List).first;
    final conv = (await sendJson('GET', '/v1/conversations/$id', null))['body'] as Map;
    expect(conv['geolocation'], isNull);
  });
}
