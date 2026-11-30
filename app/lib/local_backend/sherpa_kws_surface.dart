import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:typed_data';

import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/audio_convert.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/local_backend/wake_word.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// Display names of every phrase in a `keywords.txt`-shaped buffer — the
/// rows the card page lists as "what it listens for".
List<String> parseKeywordLabels(String raw) => [
      for (final line in raw.split('\n'))
        if (line.trim().contains('@')) line.split('@').last.trim(),
    ].where((l) => l.isNotEmpty).toList();

/// `local-kws` card: streaming keyword spotting through sherpa-onnx
/// (zipformer transducer, int8) in-process. An exposed capability only —
/// nothing in the recording service consumes it yet; the card page switch
/// (`SharedPreferencesUtil.kwsEnabled`) records the user's intent.
class SherpaKws {
  SherpaKws._(this._modelDir);

  /// Opens the spotter over the downloaded `local-kws` model. Throws when
  /// the model is absent — the card is `requiresModel`, so a caller reaching
  /// here without it is a programming error, not a user state.
  static Future<SherpaKws> open() async {
    if (!await isOnDeviceModelDownloaded('local-kws')) {
      throw StateError('kws model not downloaded (请在供应商卡片里下载唤醒词模型)');
    }
    sherpa.initBindings();
    final dir = '${await modelsRoot()}/kws';
    return SherpaKws._(dir);
  }

  final String _modelDir;

  /// One independent spotting stream. Callers own its lifetime and must
  /// [SherpaKwsSession.dispose] it. The phrase comes from the wake-word
  /// preference unless [keywordsLine] overrides it (tests, previews).
  SherpaKwsSession createSession({double threshold = 0.25, String? keywordsLine}) {
    final prefs = SharedPreferencesUtil();
    final line = keywordsLine ??
        buildKwsKeywords(display: prefs.wakeWordDisplay, tokens: prefs.wakeWordTokens);
    final spotter = sherpa.KeywordSpotter(
      sherpa.KeywordSpotterConfig(
        model: sherpa.OnlineModelConfig(
          transducer: sherpa.OnlineTransducerModelConfig(
            encoder: '$_modelDir/encoder.int8.onnx',
            decoder: '$_modelDir/decoder.int8.onnx',
            joiner: '$_modelDir/joiner.int8.onnx',
          ),
          tokens: '$_modelDir/tokens.txt',
          numThreads: 1,
          debug: false,
        ),
        // The configured phrase ships as one keywords.txt line: no downloaded
        // file to keep in sync with the model. The size is the native buffer's
        // byte count, i.e. UTF-8, not Dart code units.
        keywordsBuf: line,
        keywordsBufSize: utf8.encode(line).length,
        keywordsThreshold: threshold,
      ),
    );
    return SherpaKwsSession._(spotter);
  }
}

/// Tokens the downloaded KWS model can match, read from its `tokens.txt`.
/// Null when the model is absent; empty when present but unreadable.
Future<Set<String>?> kwsModelTokens() async {
  if (!await isOnDeviceModelDownloaded('local-kws')) return null;
  final file = File('${await modelsRoot()}/kws/tokens.txt');
  if (!await file.exists()) return const {};
  final tokens = <String>{};
  for (final line in await file.readAsLines()) {
    final token = line.trim().split(RegExp(r'\s+')).first;
    if (token.isNotEmpty) tokens.add(token);
  }
  return tokens;
}

class SherpaKwsSession {
  SherpaKwsSession._(this._spotter) {
    _stream = _spotter.createStream();
  }

  final sherpa.KeywordSpotter _spotter;
  late final sherpa.OnlineStream _stream;
  var _disposed = false;

  /// Feeds one PCM16 16 kHz chunk. Returns the display name of a phrase the
  /// spotter just recognised, or null. The stream resets after a hit.
  String? accept(Uint8List pcm16) {
    if (_disposed || pcm16.isEmpty) return null;
    _stream.acceptWaveform(samples: pcm16ToFloats(pcm16), sampleRate: 16000);
    while (_spotter.isReady(_stream)) {
      _spotter.decode(_stream);
    }
    final keyword = _spotter.getResult(_stream).keyword;
    if (keyword.isEmpty) return null;
    _spotter.reset(_stream);
    return keyword;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _stream.free();
    _spotter.free();
  }
}
