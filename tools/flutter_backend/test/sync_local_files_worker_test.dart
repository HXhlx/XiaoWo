import 'dart:ffi';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_backend/src/sync_local_files.dart';
import 'package:opus_dart/opus_dart.dart';
import 'package:test/test.dart';

/// The host's system libopus. A missing library is a hard failure here: the
/// worker-isolate opus initialization is exactly what this test guards, so it
/// must never be skipped.
const String _hostOpus = '/usr/lib/x86_64-linux-gnu/libopus.so.0';

/// Loads the host's system libopus. A missing library is a hard failure here:
/// the worker-isolate opus initialization is exactly what this test guards, so
/// it must never be skipped. Dynamic mirrors opus_dart's conditional-import
/// `DynamicLibrary` parameter on `initOpus`.
dynamic _openHostOpus() {
  try {
    return DynamicLibrary.open(_hostOpus);
  } on ArgumentError catch (e) {
    throw StateError('this regression test needs the system libopus at $_hostOpus: $e');
  }
}

void main() {
  setUpAll(() {
    // The encoder lives on the test's own isolate; the decode runs in the
    // worker, which must initialize opus there itself. The ignore covers
    // opus_dart's conditional-import DynamicLibrary type (see the backend's
    // _ensureOpusInitialized).
    // ignore: argument_type_not_assignable
    initOpus(_openHostOpus());
  });

  test('the WAL decode worker decodes real opus frames', () async {
    final encoder = SimpleOpusEncoder(sampleRate: 16000, channels: 1, application: Application.audio);
    addTearDown(encoder.destroy);

    // Three 20 ms frames of a 440 Hz tone at 16 kHz mono, encoded for real.
    final frames = <Uint8List>[];
    for (var f = 0; f < 3; f++) {
      final pcm = Int16List(320);
      for (var i = 0; i < pcm.length; i++) {
        pcm[i] = (math.sin(2 * math.pi * 440 * (f * 320 + i) / 16000) * 8000).round();
      }
      frames.add(encoder.encode(input: pcm));
    }

    final decoded = await decodeWalAudioInWorker(frames);

    expect(decoded.pcm16.length, frames.length * 320 * 2);
    expect(decoded.energy.isEmpty, isFalse);
    expect(decoded.energy.meanAbs, greaterThan(kSilenceMeanAbs));
  });
}
