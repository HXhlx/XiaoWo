import 'dart:convert';
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:typed_data';

import 'package:opus_dart/opus_dart.dart' as opus_dart;

/// One uploaded file from `POST /v2/sync-local-files`: the multipart part
/// named `files` with its client filename.
class SyncUploadFile {
  SyncUploadFile({required this.filename, required this.bytes});
  final String filename;
  final Uint8List bytes;
}

/// Extracts the `boundary=` parameter from a Content-Type header value.
/// Returns null when the header is not multipart or has no boundary.
String? multipartBoundary(String contentType) {
  if (!contentType.toLowerCase().contains('multipart/')) return null;
  for (final raw in contentType.split(';')) {
    final param = raw.trim();
    final lower = param.toLowerCase();
    if (lower.startsWith('boundary=')) {
      var value = param.substring(9);
      if (value.startsWith('"') && value.endsWith('"') && value.length >= 2) {
        value = value.substring(1, value.length - 1);
      }
      if (value.isNotEmpty) return value;
    }
  }
  return null;
}

/// Parses a multipart/form-data body and returns every part named `files`
/// that carries a `filename` attribute — the WAL `.bin` blobs the app sends.
///
/// Pure function: no platform IO, no streaming, tolerates binary payloads.
/// Throws [FormatException] when the boundary is missing or the body is so
/// malformed no part can be read.
List<SyncUploadFile> parseMultipartFiles(Uint8List body, String contentType) {
  final boundary = multipartBoundary(contentType);
  if (boundary == null) throw const FormatException('not a multipart body');
  final delim = utf8.encode('--$boundary');
  final files = <SyncUploadFile>[];
  var cursor = 0;
  while (true) {
    final partStart = _indexOf(body, delim, cursor);
    if (partStart < 0) break;
    var afterDelim = partStart + delim.length;
    // Closing delimiter `--boundary--` ends the body.
    if (afterDelim + 1 < body.length && body[afterDelim] == 0x2D && body[afterDelim + 1] == 0x2D) {
      break;
    }
    // Header block starts after the delimiter line's CRLF.
    if (afterDelim + 1 < body.length && body[afterDelim] == 0x0D && body[afterDelim + 1] == 0x0A) {
      afterDelim += 2;
    }
    final headerEnd = _indexOf(body, _crlfCrlf, afterDelim);
    if (headerEnd < 0) break;
    final dataStart = headerEnd + 4;
    // The next delimiter (or end of body) bounds the payload; the CRLF before
    // a delimiter is framing, not data.
    final nextDelim = _indexOf(body, delim, dataStart);
    if (nextDelim < 0) break;
    var dataEnd = nextDelim;
    if (dataEnd >= 2 && body[dataEnd - 2] == 0x0D && body[dataEnd - 1] == 0x0A) {
      dataEnd -= 2;
    }
    final headers = latin1.decode(body.sublist(afterDelim, headerEnd));
    final disposition = _headerLine(headers, 'content-disposition');
    if (disposition != null && _headerParam(disposition, 'name') == 'files') {
      final filename = _headerParam(disposition, 'filename');
      if (filename != null && filename.isNotEmpty) {
        files.add(SyncUploadFile(filename: filename, bytes: body.sublist(dataStart, dataEnd)));
      }
    }
    cursor = nextDelim;
  }
  return files;
}

/// Parses the WAL `.bin` framing: little-endian uint32 length + payload,
/// repeated — the mirror of the app's `wal_frame_encoder.dart`.
/// Throws [FormatException] on a truncated or trailing-garbage frame.
List<Uint8List> parseWalFrames(Uint8List bin) {
  final frames = <Uint8List>[];
  final data = ByteData.sublistView(bin);
  var offset = 0;
  while (offset < bin.length) {
    if (offset + 4 > bin.length) {
      throw FormatException('truncated frame header at $offset of ${bin.length}');
    }
    final length = data.getUint32(offset, Endian.little);
    offset += 4;
    if (offset + length > bin.length) {
      throw FormatException('truncated frame payload at $offset of ${bin.length}');
    }
    frames.add(Uint8List.sublistView(bin, offset, offset + length));
    offset += length;
  }
  return frames;
}

/// Decodes one opus frame into its PCM16 LE bytes.
typedef OpusFrameDecoder = Uint8List Function(Uint8List frame);

/// Builds a fresh stateful decoder; one per audio stream.
typedef OpusFrameDecoderFactory = OpusFrameDecoder Function();

/// Loads the platform's native libopus. opus_dart's binding is per-isolate,
/// so whoever first touches the decoder must initialize it: the Android app
/// ships the same `libopus.so` its opus_flutter plugin opens, iOS links it
/// into the process, and a Linux host test reads the system package. Dynamic:
/// opus_dart's `initOpus` is typed against a conditional-import
/// `DynamicLibrary`, so the platform handle is cast at the call.
dynamic _openOpusLibrary() {
  if (Platform.isIOS) return DynamicLibrary.process();
  return DynamicLibrary.open(Platform.isAndroid ? 'libopus.so' : 'libopus.so.0');
}

bool _opusInitialized = false;

void _ensureOpusInitialized() {
  if (_opusInitialized) return;
  // opus_dart's ApiObject is a per-isolate `late final`: a second `initOpus`
  // throws LateInitializationError. The embedded backend shares the app's UI
  // isolate, which already initialized it (main.dart `initOpus`); the blind
  // re-init here threw and the from-segments WAL decode came back empty, so
  // diarization produced no speakers (D-B7c-4). Probe the live binding first;
  // only init when it is not yet bound on this isolate.
  try {
    opus_dart.getOpusVersion();
    _opusInitialized = true;
    return;
  } on Error {
    // LateInitializationError before any init: fall through and initialize.
  } catch (_) {
    // Any other probe failure also means "not initialized yet".
  }
  // opus_dart's `initOpus` resolves its parameter through a wasm/ffi
  // conditional import, so the analyzer types it against wasm_ffi's
  // DynamicLibrary; at runtime it is dart:ffi's, which fits. strict-casts
  // cannot name the wasm type, hence the ignore.
  // ignore: argument_type_not_assignable
  opus_dart.initOpus(_openOpusLibrary());
  _opusInitialized = true;
}

/// Default decoder backed by opus_dart's `SimpleOpusDecoder` (16k mono,
/// matching the app's encoder). Constructing it touches the native opus
/// library, so it is only ever built lazily inside this factory — pure-Dart
/// tests inject a fake instead of ever calling this.
OpusFrameDecoder defaultOpusFrameDecoderFactory() {
  // The WAL decode runs in an Isolate.run worker with its own opus_dart
  // binding; initialize there before the decoder touches it.
  _ensureOpusInitialized();
  final decoder = opus_dart.SimpleOpusDecoder(sampleRate: 16000, channels: 1);
  // shortcut: asUint8List relies on little-endian hosts, when any LE target arrives
  return (frame) {
    final samples = decoder.decode(input: frame);
    return samples.buffer.asUint8List(samples.offsetInBytes, samples.lengthInBytes);
  };
}

/// One WAL file decoded: a single PCM16 LE stream plus the energy the noise
/// gate reads. Pure data, so it crosses an isolate boundary.
class DecodedWalAudio {
  DecodedWalAudio(this.pcm16, this.energy);

  final Uint8List pcm16;
  final Pcm16Energy energy;
}

/// Loudness of a PCM16 stream, the noise gate's input. Values are absolute
/// 16-bit sample units (32768 = full scale; 150 ≈ −47 dBFS mean).
class Pcm16Energy {
  const Pcm16Energy({
    required this.samples,
    required this.meanAbs,
    required this.peakAbs,
    required this.loudestSecondMeanAbs,
  });

  final int samples;
  final int meanAbs;
  final int peakAbs;
  final int loudestSecondMeanAbs;

  bool get isEmpty => samples == 0;
}

Pcm16Energy measurePcm16Energy(Uint8List pcm16, {int sampleRate = 16000}) {
  final count = pcm16.length ~/ 2;
  if (count == 0) {
    return const Pcm16Energy(samples: 0, meanAbs: 0, peakAbs: 0, loudestSecondMeanAbs: 0);
  }
  final bd = ByteData.sublistView(pcm16);
  final window = sampleRate; // one second
  var absSum = 0, peak = 0, windowAbsSum = 0, loudestWindow = 0;
  for (var i = 0; i < count; i++) {
    final v = bd.getInt16(i * 2, Endian.little).abs();
    absSum += v;
    if (v > peak) peak = v;
    windowAbsSum += v;
    if ((i + 1) % window == 0) {
      if (windowAbsSum > loudestWindow) loudestWindow = windowAbsSum;
      windowAbsSum = 0;
    }
  }
  if (windowAbsSum > loudestWindow) loudestWindow = windowAbsSum;
  return Pcm16Energy(
    samples: count,
    meanAbs: absSum ~/ count,
    peakAbs: peak,
    loudestSecondMeanAbs: loudestWindow ~/ window,
  );
}

/// Audio quieter than this (whole file and its loudest second) carries no
/// recoverable speech: a muted or dead microphone, digital silence. STT is
/// skipped and no conversation is minted.
const int kSilenceMeanAbs = 150;
const int kSilenceSecondMeanAbs = 300;

/// Mean level under which a one-word transcript is read as a recognizer
/// hallucination on room noise rather than something a person said.
const int kNoiseFloorMeanAbs = 700;

/// Whether [pcm16] is silence: nothing anywhere near speech level.
bool isSilentEnergy(Pcm16Energy energy) =>
    energy.isEmpty || (energy.meanAbs < kSilenceMeanAbs && energy.loudestSecondMeanAbs < kSilenceSecondMeanAbs);

/// Whether [text] has the shape a recognizer emits on noise: nothing but
/// punctuation, a single letter, or one filler word ("Yeah.", "The.", "我。",
/// "嗯嗯。") — never an utterance worth a conversation.
bool isHallucinationShaped(String text) {
  final compact = text.replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '');
  if (compact.isEmpty) return true;
  final cjk = compact.replaceAll(RegExp(r'[^\u4e00-\u9fff\u3400-\u4dbf]'), '');
  final latin = compact.replaceAll(RegExp(r'[^a-zA-Z]'), '').toLowerCase();
  if (cjk.isEmpty) {
    if (latin.isEmpty) return compact.runes.length <= 1;
    return latin.length <= 1 || (latin.length <= 4 && _fillerLatin.contains(latin));
  }
  if (latin.isNotEmpty) return false;
  if (cjk.length == 1) return true;
  return cjk.length <= 3 && cjk.runes.every((r) => _fillerCjk.runes.contains(r));
}

/// The gate: a filler-shaped transcript over room-level noise is dropped.
bool isNoiseHallucination(Pcm16Energy energy, String text) =>
    isHallucinationShaped(text) && energy.meanAbs < kNoiseFloorMeanAbs;

/// Whether a transcript carries no words at all: nothing but punctuation and
/// whitespace. Same rule the on-device live provider applies (a `.`-only result
/// from a silent window is not content). Independent of level, so a punctuated
/// nothing over loud audio still never mints a conversation.
bool hasNoWords(String text) => text.replaceAll(RegExp(r'[\p{P}\s]+', unicode: true), '').isEmpty;

const _fillerLatin = {
  'yeah',
  'the',
  'a',
  'an',
  'no',
  'nope',
  'nah',
  'uh',
  'uhh',
  'um',
  'umm',
  'hmm',
  'hmmm',
  'hm',
  'oh',
  'ooh',
  'ah',
  'ahh',
  'hey',
  'hi',
  'hello',
  'you',
  'i',
  'me',
  'we',
  'he',
  'she',
  'it',
  'is',
  'am',
  'are',
  'do',
  'to',
  'of',
  'in',
  'on',
  'and',
  'so',
  'ok',
  'okay',
  'well',
  'right',
  'like',
  'yes',
  'bye',
  'sorry',
  'please',
  'thanks',
  'thank',
  'huh',
  'err',
  'blah',
};
const _fillerCjk = '嗯啊呃哦噢唉哎呵哈呀呦呜嘿诶欸';

/// Decodes every framed-opus packet with [decode] into one PCM16 stream and
/// measures it. Synchronous and pure: the caller decides which isolate.
DecodedWalAudio decodeWalFramesToPcm(List<Uint8List> frames, OpusFrameDecoder decode) {
  final builder = BytesBuilder(copy: false);
  for (final frame in frames) {
    builder.add(decode(frame));
  }
  final pcm = builder.takeBytes();
  return DecodedWalAudio(pcm, measurePcm16Energy(pcm));
}

/// Production decode. The pure-Dart opus decoder spends seconds of CPU on a
/// 60 s file, and this backend shares the Flutter UI isolate, so the work
/// runs in a short-lived worker. A test that injected a fake decoder must
/// call [decodeWalFramesToPcm] inline instead — a closure cannot cross an
/// isolate boundary.
Future<DecodedWalAudio> decodeWalAudioInWorker(List<Uint8List> frames) =>
    Isolate.run(() => decodeWalFramesToPcm(frames, defaultOpusFrameDecoderFactory()));

/// Why one uploaded file failed. The client keeps a WAL whose batch failed
/// for [sttUnavailable] (retry once a model is downloaded) and gives up on
/// one that failed for [invalidInput]; a whole batch of either is told so by
/// a reason code it understands.
enum SyncFileFailure { sttUnavailable, invalidInput, other }

/// `reason_code` for a job in which nothing was handled, from its failures:
/// the client's permanent-input codes only when every failure is one, the
/// retryable STT code only when every failure is one, else a plain retry.
String syncFailureReasonCode(List<SyncFileFailure> failures) {
  if (failures.isNotEmpty && failures.every((f) => f == SyncFileFailure.sttUnavailable)) {
    return 'stt_unavailable';
  }
  if (failures.isNotEmpty && failures.every((f) => f == SyncFileFailure.invalidInput)) {
    return 'sync_invalid_audio';
  }
  return 'sync_failed';
}

final Uint8List _crlfCrlf = Uint8List.fromList([0x0D, 0x0A, 0x0D, 0x0A]);

/// Stable per-file conversation id derived from the WAL filename (FNV-1a):
/// re-uploads of the same file reach the same conversation instead of
/// minting duplicates. Client WAL names are per-recording unique.
String walConversationId(String filename) {
  var hash = 0xcbf29ce484222325;
  for (final unit in filename.codeUnits) {
    hash ^= unit;
    hash *= 0x100000001b3;
  }
  return 'sync-${hash.toRadixString(16)}';
}

/// The WAL recording start (epoch ms), parsed from the file name's trailing
/// `_<timerStart>` (the app's `getFileNameByTimeStarts`, where timerStart is
/// epoch seconds). The real device names a file `..._<epoch>.<micro>.bin`
/// (e.g. `..._fs320_1796653026.425291.bin`): the epoch is whole seconds and a
/// fractional microsecond tail follows before `.bin`. The tail is optional so
/// older names with a bare integer epoch (`..._1796653026.bin`) still parse.
/// Null when the name carries no parseable epoch — the merge then has no
/// capture time and mints a new conversation, as an unparseable upload always
/// could.
DateTime? walRecordingStart(String filename) {
  final m = RegExp(r'_(\d{9,13})(?:\.\d{1,9})?\.bin$').firstMatch(filename);
  if (m == null) return null;
  final seconds = int.tryParse(m.group(1)!);
  if (seconds == null) return null;
  return DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
}

int _indexOf(Uint8List haystack, List<int> needle, int from) {
  if (from >= haystack.length) return -1;
  outer:
  for (var i = from; i + needle.length <= haystack.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

String? _headerLine(String headerBlock, String lowerName) {
  for (final line in headerBlock.split('\r\n')) {
    final colon = line.indexOf(':');
    if (colon < 0) continue;
    if (line.substring(0, colon).trim().toLowerCase() == lowerName) {
      return line.substring(colon + 1).trim();
    }
  }
  return null;
}

/// `name="value"` parameter of a Content-Disposition value; RFC 2231/extended
/// forms are not used by the app's http client.
String? _headerParam(String disposition, String name) {
  final match = RegExp('$name="([^"]*)"').firstMatch(disposition);
  return match?.group(1);
}
