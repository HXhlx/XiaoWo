import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_backend/src/conversation.dart';
import 'package:flutter_backend/src/db.dart';
import 'package:flutter_backend/src/store.dart';
import 'package:flutter_backend/src/sync_local_files.dart' show parseWalFrames;
import 'package:opus_dart/opus_dart.dart';
import 'package:test/test.dart';

/// D-B7c-3: the sync lane kept raw PCM (1.92 MB/min) instead of Opus because
/// the encode silently fell back. The real cause is NOT a missing libopus (the
/// APK ships it): opus_dart's `ApiObject` is a per-isolate `late final`, and
/// the embedded backend shares the app's UI isolate, which already ran
/// `initOpus` (app/lib/main.dart). A blind second `initOpus` threw
/// LateInitializationError and the encode fell back to PCM.
///
/// This test reproduces the shared-isolate shape: it initializes opus on the
/// test isolate up front (exactly as the app does), then asks the store to
/// encode kept audio. Before the fix that second init threw and the row stayed
/// pcm16; after making the init idempotent the row is stored as opus.
const String _hostOpus = '/usr/lib/x86_64-linux-gnu/libopus.so.0';

dynamic _openHostOpus() {
  try {
    return DynamicLibrary.open(_hostOpus);
  } on ArgumentError catch (e) {
    throw StateError('this regression test needs the system libopus at $_hostOpus: $e');
  }
}

Uint8List tone(int samples) {
  final pcm = Int16List(samples);
  for (var i = 0; i < samples; i++) {
    pcm[i] = (math.sin(2 * math.pi * 440 * i / 16000) * 8000).round();
  }
  return pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes);
}

void main() {
  setUpAll(() {
    // Mirror the app: opus is already initialized on the shared isolate before
    // the backend's encode runs. The backend must NOT re-init (that is the bug).
    // ignore: argument_type_not_assignable
    initOpus(_openHostOpus());
  });

  test('kept audio is stored as opus when opus is already initialized (D-B7c-3)', () async {
    final db = LocalDb.inMemory();
    addTearDown(db.close);
    await db.migrate();
    final store = ConversationStore(db);
    store.upsert(
      Conversation(id: 'codec-test', startedAt: DateTime(2026, 12, 11), status: 'completed', source: 'phone'),
    );
    // 3 s of a 440 Hz tone: 48000 samples = 96000 PCM bytes; opus should be
    // a small fraction of that.
    final pcm = tone(48000);
    store.appendConversationAudioCompressed('codec-test', pcm);
    final rows = store.conversationAudioRows('codec-test');
    expect(rows, hasLength(1));
    // The stored codec must be opus, not the pcm16 fallback that made a 60 s
    // clip ~1.92 MB.
    final codec = db.db.select('SELECT codec, length(pcm) AS n FROM conversation_audio WHERE conversation_id = ?', [
      'codec-test',
    ]).first;
    expect(codec['codec'], 'opus', reason: 'libopus is present and initialized; no PCM fallback');
    expect((codec['n'] as int) < pcm.length ~/ 4, isTrue, reason: 'opus is much smaller than raw PCM');
    // And it decodes back to (near) the original length.
    final audio = store.conversationAudio('codec-test');
    expect(audio, isNotNull);
    expect(audio!.pcm.length, closeTo(pcm.length, 640));
  });

  test('a codec=wal reference to a real WAL decodes to non-empty PCM (D-B7c-4)', () async {
    // D-B7c-4: the from-segments lane keeps a `codec:'wal'` + source_path row
    // and diarizes from that reference. The decode path here ran INLINE on the
    // shared isolate and re-inited opus → LateInitializationError → empty bytes
    // → diarization saw nothing, every segment stayed SPEAKER_00. With the
    // idempotent init the WAL decodes to real audio the diarizer can split.
    final db = LocalDb.inMemory();
    addTearDown(db.close);
    await db.migrate();
    final store = ConversationStore(db);
    store.upsert(
      Conversation(id: 'wal-test', startedAt: DateTime(2026, 12, 11), status: 'completed', source: 'phone'),
    );

    // Write a real WAL file: WAL-framed opus at the app's 20 ms/320-sample frame.
    final encoder = SimpleOpusEncoder(sampleRate: 16000, channels: 1, application: Application.audio);
    addTearDown(encoder.destroy);
    final b = BytesBuilder(copy: false);
    for (var f = 0; f < 150; f++) {
      final pcm = Int16List(320);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = (math.sin(2 * math.pi * 440 * (f * 320 + i) / 16000) * 8000).round();
      }
      final packet = encoder.encode(input: pcm);
      final hdr = ByteData(4)..setUint32(0, packet.length, Endian.little);
      b.add(hdr.buffer.asUint8List());
      b.add(packet);
    }
    final dir = await Directory.systemTemp.createTemp('wal-decode-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/audio_x_fs320_1752000000.425291.bin');
    await file.writeAsBytes(b.takeBytes());
    // Sanity: the file is real framed-opus the parser recognizes.
    expect(parseWalFrames(await file.readAsBytes()).length, 150);

    store.appendConversationAudio('wal-test', Uint8List(0), codec: 'wal', sourcePath: file.path);
    final audio = store.conversationAudio('wal-test');
    expect(audio, isNotNull);
    expect(audio!.pcm, isNotEmpty, reason: 'the referenced WAL decodes to real PCM for diarization');
    expect(audio.pcm.length, closeTo(150 * 320 * 2, 640));
  });
}
