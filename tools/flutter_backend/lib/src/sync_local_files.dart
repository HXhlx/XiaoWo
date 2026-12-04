import 'dart:convert';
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

/// Default decoder backed by opus_dart's `SimpleOpusDecoder` (16k mono,
/// matching the app's encoder). Constructing it touches the native opus
/// library, so it is only ever built lazily inside this factory — pure-Dart
/// tests inject a fake instead of ever calling this.
OpusFrameDecoder defaultOpusFrameDecoderFactory() {
  final decoder = opus_dart.SimpleOpusDecoder(sampleRate: 16000, channels: 1);
  // shortcut: asUint8List relies on little-endian hosts, when any LE target arrives
  return (frame) {
    final samples = decoder.decode(input: frame);
    return samples.buffer.asUint8List(samples.offsetInBytes, samples.lengthInBytes);
  };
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
