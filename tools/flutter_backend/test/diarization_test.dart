import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_backend/embedded.dart';
import 'package:flutter_backend/src/conversation.dart';
import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/diarization.dart';
import 'package:flutter_backend/src/provider_router.dart';
import 'package:flutter_backend/src/store.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:web_socket_channel/io.dart';

void main() {
  group('matchSpeakers', () {
    final segments = [
      TranscriptSegment(text: 'a', isUser: true, start: 0, end: 2),
      TranscriptSegment(text: 'b', isUser: true, start: 2, end: 5),
      TranscriptSegment(text: 'c', isUser: true, start: 9, end: 10),
    ];

    test('the span with the longest overlap labels each segment', () {
      final spans = [const DiarSpan(start: 0, end: 2.5, speaker: 1), const DiarSpan(start: 2.5, end: 6, speaker: 0)];
      // 'b' (2–5) overlaps span 0 by 0.5s and span 1 by 2.5s → speaker 0.
      expect(matchSpeakers(segments, spans), ['SPEAKER_01', 'SPEAKER_00', 'SPEAKER_00']);
    });

    test('a segment with no overlapping span keeps its live label', () {
      final labelled = [TranscriptSegment(text: 'a', isUser: true, start: 0, end: 1, speaker: 'SPEAKER_07')];
      expect(matchSpeakers(labelled, const [DiarSpan(start: 5, end: 6, speaker: 0)]), ['SPEAKER_07']);
    });

    test('empty spans keep every label', () {
      expect(matchSpeakers(segments, const []), ['SPEAKER_00', 'SPEAKER_00', 'SPEAKER_00']);
    });

    test('labels are zero-padded cluster indices', () {
      expect(speakerLabel(3), 'SPEAKER_03');
      expect(speakerLabel(12), 'SPEAKER_12');
    });
  });

  group('conversation audio scratch', () {
    late LocalDb db;
    late ConversationStore store;

    setUp(() async {
      db = LocalDb.inMemory();
      await db.migrate();
      store = ConversationStore(db);
    });

    tearDown(() => db.close());

    test('chunks come back concatenated in arrival order with the sample rate', () {
      store.appendConversationAudio('c1', Uint8List.fromList([1, 2]), sampleRate: 8000);
      store.appendConversationAudio('c1', Uint8List.fromList([3, 4, 5]), sampleRate: 8000);
      final audio = store.conversationAudio('c1')!;
      expect(audio.pcm, [1, 2, 3, 4, 5]);
      expect(audio.sampleRate, 8000);
      expect(store.conversationAudio('other'), isNull);
    });

    test('rekey moves the rows and clear drops them', () {
      store.appendConversationAudio('placeholder', Uint8List.fromList([1]));
      store.rekeyConversationAudio('placeholder', 'real');
      expect(store.conversationAudio('placeholder'), isNull);
      expect(store.conversationAudio('real')!.pcm, [1]);
      store.clearConversationAudio('real');
      expect(store.conversationAudio('real'), isNull);
    });

    test('sweep removes rows older than the horizon only', () {
      store.appendConversationAudio('fresh', Uint8List.fromList([1]));
      db.db.execute(
        'INSERT INTO conversation_audio (conversation_id, pcm, sample_rate, created_at) '
        "VALUES ('old', x'00', 16000, '2020-01-01T00:00:00.000')",
      );
      expect(store.sweepConversationAudio(const Duration(days: 1)), 1);
      expect(store.conversationAudio('old'), isNull);
      expect(store.conversationAudio('fresh'), isNotNull);
    });

    test('deleting the conversation drops its kept audio', () {
      store.appendConversationAudio('c1', Uint8List.fromList([1]));
      store.delete('c1');
      expect(store.conversationAudio('c1'), isNull);
    });

    test('applySpeakerLabels rewrites speakers in start order', () {
      store.replaceSegments('c1', [
        TranscriptSegment(text: 'b', isUser: true, start: 3, end: 5),
        TranscriptSegment(text: 'a', isUser: true, start: 0, end: 2),
      ]);
      store.applySpeakerLabels('c1', ['SPEAKER_01', 'SPEAKER_00']);
      final segs = store.segments('c1'); // start order: a, b
      expect(segs.map((s) => s.speaker), ['SPEAKER_01', 'SPEAKER_00']);
      // A shorter list only labels the leading segments.
      store.applySpeakerLabels('c1', ['SPEAKER_05']);
      expect(store.segments('c1').map((s) => s.speaker), ['SPEAKER_05', 'SPEAKER_00']);
    });
  });

  group('card switches', () {
    late LocalDb db;
    setUp(() async {
      db = LocalDb.inMemory();
      await db.migrate();
    });
    tearDown(() => db.close());

    test('audio_denoise is off by default and round-trips through flags()', () {
      final router = ProviderRouter(db);
      expect(router.flags(), {'audio_denoise': false});
      router.setAudioDenoise(true);
      expect(router.audioDenoise, isTrue);
      expect(router.flags(), {'audio_denoise': true});
      router.setAudioDenoise(false);
      expect(router.flags(), {'audio_denoise': false});
    });

    test('denoiseActive needs the switch, a surface and the model', () {
      final off = ProviderRouter(db, localDenoise: _FlipDenoise());
      expect(off.denoiseActive, isFalse, reason: 'switch off');
      off.setAudioDenoise(true);
      expect(off.denoiseActive, isFalse, reason: 'model not downloaded');
      off.keys.setModelState('local-denoise', model: '', sizeBytes: 1);
      expect(off.denoiseActive, isTrue);

      final bare = ProviderRouter(db, localDenoise: _FlipDenoise());
      bare.setAudioDenoise(true);
      bare.keys.setModelState('local-denoise', model: '', sizeBytes: 1);
      // Same connection now says yes; a router with no surface says no.
      expect(ProviderRouter(db).denoiseActive, isFalse, reason: 'no surface');
      expect(bare.denoiseActive, isTrue);
    });

    test('diarizationActive needs a surface and the model', () {
      final router = ProviderRouter(db, localDiar: _FakeDiar());
      expect(router.diarizationActive, isFalse);
      router.keys.setModelState('local-diar', model: '', sizeBytes: 1);
      expect(router.diarizationActive, isTrue);
      expect(ProviderRouter(db).diarizationActive, isFalse);
    });
  });

  group('/v4/listen → finalize', () {
    // 12s of PCM16 at 8 kHz: two 6s STT batches, one 10s diarization window.
    final audio = Uint8List.fromList(List<int>.filled(8000 * 2 * 12, 7));

    test('the kept capture is diarized and labelled at finalize, then retained', () async {
      final diar = _FakeDiar(
        spans: const [DiarSpan(start: 0, end: 2.5, speaker: 1), DiarSpan(start: 2.5, end: 6, speaker: 0)],
      );
      final (server, path) = await _boot(diar: diar);
      final db2 = _openSide(path);
      await _capture(
        server,
        audio,
        clientConversationId: 'c1',
        until: () => ConversationStore(db2).conversationAudio('c1')?.pcm.length == audio.length,
      );

      // Rows exist before finalize, with the whole capture.
      final kept = ConversationStore(db2).conversationAudio('c1');
      expect(kept, isNotNull);
      expect(kept!.pcm.length, audio.length);
      expect(kept.sampleRate, 8000);

      _seedConversation(db2, 'c1', withTranscript: false);
      final fin = await http.post(Uri.parse('${server.uri}/v1/conversations/c1/finalize'));
      expect(fin.statusCode, 200, reason: fin.body);

      expect(diar.seen.length, 1);
      expect(diar.seen.single.$1, audio.length);
      expect(diar.seen.single.$2, 8000);
      final conv = jsonDecode((await http.get(Uri.parse('${server.uri}/v1/conversations/c1'))).body);
      final speakers = [for (final s in conv['transcript'] as List) s['speaker']];
      expect(speakers, ['SPEAKER_01', 'SPEAKER_00']);
      expect(
        ConversationStore(db2).conversationAudio('c1')?.pcm.length,
        audio.length,
        reason: 'audio stays after finalize for the retention window',
      );
    });

    test('finalize without kept audio leaves the transcript untouched', () async {
      final diar = _FakeDiar();
      final (server, path) = await _boot(diar: diar);
      final db2 = _openSide(path);
      _seedConversation(db2, 'desktop');
      expect((await http.post(Uri.parse('${server.uri}/v1/conversations/desktop/finalize'))).statusCode, 200);
      expect(diar.seen, isEmpty);
      final conv = jsonDecode((await http.get(Uri.parse('${server.uri}/v1/conversations/desktop'))).body);
      expect([for (final s in (conv['transcript'] as List)) s['speaker']], ['SPEAKER_00', 'SPEAKER_00']);
    });

    test('a diarizer error never blocks the pipeline and keeps the audio', () async {
      final (server, path) = await _boot(diar: _FakeDiar(error: StateError('model exploded')));
      final db2 = _openSide(path);
      await _capture(
        server,
        audio,
        clientConversationId: 'c1',
        until: () => ConversationStore(db2).conversationAudio('c1')?.pcm.length == audio.length,
      );
      _seedConversation(db2, 'c1', withTranscript: false);
      final fin = await http.post(Uri.parse('${server.uri}/v1/conversations/c1/finalize'));
      expect(fin.statusCode, 200, reason: fin.body);
      expect(ConversationStore(db2).conversationAudio('c1')?.pcm.length, audio.length);
    });

    test('without a client id the capture stays until the retention sweep', () async {
      final (server, path) = await _boot(diar: _FakeDiar());
      final db2 = _openSide(path);
      int rows() => db2.db.select('SELECT COUNT(*) AS n FROM conversation_audio').first['n'] as int;
      await _capture(server, audio, until: () => rows() > 0);
      expect(rows(), greaterThan(0));
    });

    test('a late client_conversation_id moves the kept rows under the real id', () async {
      final (server, path) = await _boot(diar: _FakeDiar());
      final db2 = _openSide(path);
      await _capture(
        server,
        audio,
        lateConversationId: 'late',
        until: () => ConversationStore(db2).conversationAudio('late')?.pcm.length == audio.length,
      );
      expect(ConversationStore(db2).conversationAudio('late')!.pcm.length, audio.length);
    });

    test('denoised chunks are what STT sees; a failing session fails open', () async {
      final stt = _RecordingStt();
      final flip = _FlipDenoise();
      final (server, _) = await _boot(stt: stt, denoise: flip);
      // Model present but switch off: the stream is untouched.
      await _capture(server, audio, clientConversationId: 'c1', until: () => stt.firstBytes.isNotEmpty);
      expect(stt.firstBytes, [7], reason: 'off: raw chunk reaches STT');
      expect(flip.sessions, 0, reason: 'no session while the switch is off');

      stt.firstBytes.clear();
      await http.put(
        Uri.parse('${server.uri}/v1/provider/model'),
        body: jsonEncode({'id': 'local-denoise', 'sizeBytes': 1}),
      );
      await http.put(Uri.parse('${server.uri}/v1/provider/flags'), body: jsonEncode({'audio_denoise': true}));
      await _capture(server, audio, clientConversationId: 'c2', until: () => flip.freed == 1);
      expect(flip.sessions, 1, reason: 'one session per connection');
      expect(flip.freed, 1, reason: 'freed when the capture ends');
      expect(stt.firstBytes, [0xF8], reason: 'denoised chunk reaches STT');

      final failing = _RecordingStt();
      final (server2, _) = await _boot(stt: failing, denoise: _ThrowingDenoise());
      await http.put(
        Uri.parse('${server2.uri}/v1/provider/model'),
        body: jsonEncode({'id': 'local-denoise', 'sizeBytes': 1}),
      );
      await http.put(Uri.parse('${server2.uri}/v1/provider/flags'), body: jsonEncode({'audio_denoise': true}));
      await _capture(server2, audio, clientConversationId: 'c3', until: () => failing.firstBytes.isNotEmpty);
      expect(failing.firstBytes, [7], reason: 'failure passes the raw chunk through');
    });
  });
}

/// Boots an embedded server on a temp DB with the local-diar model marked
/// downloaded (so `/v4/listen` keeps audio) and the given surfaces injected.
Future<(LocalBackendServer, String)> _boot({_RecordingStt? stt, _FakeDiar? diar, DenoiseSurface? denoise}) async {
  final dir = Directory.systemTemp.createTempSync('xiaowo_diar_');
  addTearDown(() => dir.deleteSync(recursive: true));
  final path = '${dir.path}/test.db';
  final server = await LocalBackendServer.start(
    dbPath: path,
    localStt: {'local-stt': stt ?? _RecordingStt()},
    localDiar: diar,
    localDenoise: denoise,
  );
  addTearDown(server.close);
  if (diar != null) {
    final res = await http.put(
      Uri.parse('${server.uri}/v1/provider/model'),
      body: jsonEncode({'id': 'local-diar', 'sizeBytes': 1}),
    );
    expect(res.statusCode, 200);
  }
  return (server, path);
}

/// Streams [audio] in one frame, stops, closes, then waits for [until] —
/// the server's end-of-capture work (last flush, audio bookkeeping) runs
/// after the client's side is already done, so only a store-level predicate
/// proves it finished.
Future<void> _capture(
  LocalBackendServer server,
  Uint8List audio, {
  String? clientConversationId,
  String? lateConversationId,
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
  if (lateConversationId != null) {
    channel.sink.add(jsonEncode({'client_conversation_id': lateConversationId}));
  }
  channel.sink.add(jsonEncode({'type': 'stop'}));
  // The server answers stop with the completion frame but keeps the socket
  // open; the client closes, and only then does the server run its
  // end-of-capture flush + audio bookkeeping.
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

LocalDb _openSide(String path) {
  // A second connection to the server's file: the test seeds and inspects
  // rows the way a client's later requests would.
  final db2 = LocalDb.open(path);
  addTearDown(db2.close);
  return db2;
}

/// Seeds the conversations row. [withTranscript] seeds two segments — skip it
/// for live captures, where `/v4/listen` now persists the streamed segments
/// itself and a seeded pair would duplicate them.
void _seedConversation(LocalDb db, String id, {bool withTranscript = true}) {
  db.db.execute(
    'INSERT INTO conversations (id, started_at, finished_at, status, source, language) '
    "VALUES (?, '2026-01-01T00:00:00.000', '2026-01-01T00:01:00.000', 'completed', 'phone', 'zh')",
    [id],
  );
  if (!withTranscript) return;
  db.db.execute(
    'INSERT INTO transcript_segments (conversation_id, text, start, end, speaker) VALUES (?, ?, 0, 2, ?), (?, ?, 3, 5, ?)',
    [id, 'a', 'SPEAKER_00', id, 'b', 'SPEAKER_00'],
  );
}

class _RecordingStt implements SttSurface {
  final firstBytes = <int>[];

  @override
  Future<SttResult> transcribePcm(Uint8List pcm16, {int sampleRate = 16000, int channels = 1, String? language}) async {
    if (pcm16.isNotEmpty) firstBytes.add(pcm16.first);
    return SttResult(
      text: 'a b',
      segments: [
        SttSegment(text: 'a', start: 0, end: 2),
        SttSegment(text: 'b', start: 3, end: 5),
      ],
    );
  }

  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) async =>
      SttResult(text: '', segments: const []);
}

class _FakeDiar implements DiarSurface {
  _FakeDiar({this.spans = const [], this.error});

  final List<DiarSpan> spans;
  final Object? error;
  final seen = <(int, int)>[]; // (bytes, sampleRate)

  @override
  Future<List<DiarSpan>> diarize(Uint8List pcm16, {int sampleRate = 16000}) async {
    seen.add((pcm16.length, sampleRate));
    if (error != null) throw error!;
    return spans;
  }
}

/// Inverts every byte: proof that the chunk STT sees went through the
/// denoiser.
class _FlipDenoise implements DenoiseSurface {
  int sessions = 0;
  int freed = 0;

  @override
  DenoiseSession create() {
    sessions++;
    return _FlipSession(() => freed++);
  }
}

class _FlipSession implements DenoiseSession {
  _FlipSession(this.onFree);
  final void Function() onFree;

  @override
  Uint8List process(Uint8List pcm16, {int sampleRate = 16000}) => Uint8List.fromList([for (final b in pcm16) b ^ 0xFF]);

  @override
  void free() => onFree();
}

class _ThrowingDenoise implements DenoiseSurface {
  @override
  DenoiseSession create() => _ThrowingSession();
}

class _ThrowingSession implements DenoiseSession {
  @override
  Uint8List process(Uint8List pcm16, {int sampleRate = 16000}) => throw StateError('no model');

  @override
  void free() {}
}
