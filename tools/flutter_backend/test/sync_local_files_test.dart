import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_backend/src/db.dart';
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
  final List<Uint8List> seenPcm = [];

  @override
  Future<SttResult> transcribePcm(Uint8List pcm16, {int sampleRate = 16000, int channels = 1, String? language}) async {
    seenPcm.add(pcm16);
    return SttResult(
      text: '甲乙',
      language: 'zh',
      segments: [
        SttSegment(text: '甲', start: 0.0, end: 1.0),
        SttSegment(text: '乙', start: 1.0, end: 2.0, speaker: '00'),
      ],
    );
  }

  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) async => throw SttException('not used');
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

  Future<Map<String, dynamic>> sendRaw(String method, String path, Uint8List body, String contentType) async {
    final req = Request(method, Uri.parse('http://localhost$path'), body: body, headers: {'content-type': contentType});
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
    final fileA = walFrames([
      [0x11],
    ]);
    final fileB = walFrames([
      [0x22],
    ]);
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
    // File B's segments continue after file A's last end (offset 2.0).
    expect((segs[2] as Map)['start'], 2.0);
    expect((segs[3] as Map)['end'], 4.0);

    // A second upload under the same id appends instead of minting.
    final more = await sendRaw(
      'POST',
      '/v2/sync-local-files?conversation_id=conv-1',
      multipart([
        (
          filename: 'wal_c.bin',
          bytes: walFrames([
            [0x33],
          ]),
        ),
      ]),
      'multipart/form-data; boundary=test-boundary',
    );
    final jobId2 = ((more['body'] as Map)['job_id']) as String;
    final poll2 = (await sendJson('GET', '/v2/sync-local-files/$jobId2', null))['body'] as Map;
    expect((poll2['result'] as Map)['updated_memories'], ['conv-1']);
    expect((poll2['result'] as Map)['new_memories'], isEmpty);
    final conv2 = (await sendJson('GET', '/v1/conversations/conv-1', null))['body'] as Map;
    expect((conv2['transcript_segments'] as List).length, 6);
    // File C's segments continue after the 4.0s that already existed.
    expect(((conv2['transcript_segments'] as List).last as Map)['start'], 5.0);
    expect(((conv2['transcript_segments'] as List).last as Map)['end'], 6.0);
  });

  test('a corrupt WAL file is counted into errors without failing the job', () async {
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
    expect(poll['status'], 'completed');
    final result = poll['result'] as Map;
    expect(result['failed_segments'], 1);
    expect((result['errors'] as List).length, 1);
    expect((result['errors'] as List).first, contains('corrupt.bin'));
    expect(result['total_segments'], 2); // the good file still landed
    expect((result['new_memories'] as List).length, 1);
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
}
