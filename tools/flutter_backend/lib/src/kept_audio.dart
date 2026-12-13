/// Kept-capture audio codec (D-B7b-5 / 原声占用).
///
/// Before Q3 every kept capture was stored as raw PCM16 16k mono (1.92 MB per
/// minute) while the app's WAL already held the same audio — two uncompressed
/// copies. This stores the kept capture as Opus at the app's own frame shape
/// (20 ms = 320 samples, the `opusFS320` the phone records), framed exactly like
/// a WAL (`uint32 LE length + payload`, repeated), so a 60-second capture drops
/// from ~1.92 MB to ~0.28 MB (~8×). Decoding is symmetric, so every reader
/// (`conversationAudio`, diarization, voiceprints, the playback artifact) sees
/// plain PCM16 again.
///
/// The Opus codec is the same `opus_dart` binding the upload lane already
/// decodes WALs with; the first use initialises it per isolate. A host without
/// libopus keeps the PCM fallback (`codec == 'pcm16-batch'`), and a decode
/// failure falls back to the raw bytes so audio is never lost.
library;

import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:opus_dart/opus_dart.dart' as opus_dart;

import 'sync_local_files.dart' show parseWalFrames;

/// The app's Opus frame: 20 ms of 16 kHz mono audio, 320 samples / 640 PCM bytes.
const int keptSampleRate = 16000;
const int keptSamplesPerFrame = 320;
const int keptFrameBytes = keptSamplesPerFrame * 2;

dynamic _openOpusLibrary() {
  if (Platform.isIOS) return DynamicLibrary.process();
  return DynamicLibrary.open(Platform.isAndroid ? 'libopus.so' : 'libopus.so.0');
}

var _opusInitialized = false;

void _ensureOpusInitialized() {
  if (_opusInitialized) return;
  // opus_dart's ApiObject is a per-isolate `late final`, so a second
  // `initOpus` throws LateInitializationError. The embedded backend shares the
  // app's UI isolate, which already initialized it (main.dart `initOpus`); a
  // blind re-init here threw and the caller fell back to raw PCM (D-B7c-3) /
  // an empty WAL decode (D-B7c-4). Probe the existing binding first: a working
  // `getOpusVersion()` means it is already initialized on this isolate — keep
  // it and skip the re-init. Only init when the probe throws (not yet bound).
  try {
    opus_dart.getOpusVersion();
    _opusInitialized = true;
    return;
  } on Error {
    // LateInitializationError before any init: fall through and initialize.
  } catch (_) {
    // Any other probe failure (native call) also means "not usable yet".
  }
  // ignore: argument_type_not_assignable
  opus_dart.initOpus(_openOpusLibrary());
  _opusInitialized = true;
}

/// Encodes [pcm16] (16 kHz mono, little-endian) into a WAL-framed Opus blob at
/// the app's 20 ms frame size. Trailing samples too short for a full frame are
/// padded with silence. Throws when the encoder is unavailable; the caller then
/// stores PCM instead.
Uint8List encodeKeptAudio(Uint8List pcm16) {
  _ensureOpusInitialized();
  final encoder = opus_dart.SimpleOpusEncoder(
    sampleRate: keptSampleRate,
    channels: 1,
    application: opus_dart.Application.audio,
  );
  try {
    final out = BytesBuilder(copy: false);
    final samples = pcm16.length ~/ 2;
    var cursor = 0;
    while (cursor < samples) {
      final take = samples - cursor < keptSamplesPerFrame ? samples - cursor : keptSamplesPerFrame;
      final frame = Int16List(keptSamplesPerFrame); // zero-filled tail = silence
      for (var i = 0; i < take; i++) {
        frame[i] = ByteData.sublistView(pcm16).getInt16((cursor + i) * 2, Endian.little);
      }
      final packet = encoder.encode(input: frame);
      final header = ByteData(4)..setUint32(0, packet.length, Endian.little);
      out.add(header.buffer.asUint8List());
      out.add(packet);
      cursor += take;
    }
    return out.takeBytes();
  } finally {
    encoder.destroy();
  }
}

/// Decodes a WAL-framed Opus blob back to PCM16 (16 kHz mono). Returns null on
/// any failure — the caller falls back to treating the bytes as raw PCM.
Uint8List? decodeKeptAudio(Uint8List blob) {
  try {
    final frames = parseWalFrames(blob);
    if (frames.isEmpty) return null;
    _ensureOpusInitialized();
    final decoder = opus_dart.SimpleOpusDecoder(sampleRate: keptSampleRate, channels: 1);
    try {
      final out = BytesBuilder(copy: false);
      for (final frame in frames) {
        final samples = decoder.decode(input: frame);
        out.add(samples.buffer.asUint8List(samples.offsetInBytes, samples.lengthInBytes));
      }
      return out.takeBytes();
    } finally {
      decoder.destroy();
    }
  } catch (_) {
    return null;
  }
}
