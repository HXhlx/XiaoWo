import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_backend/embedded.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/utils/audio/wav_bytes.dart';

/// `local-sensevoice` card, served by sherpa-onnx running SenseVoice int8
/// in-process. Loads the model the on-demand downloader fetched; throws a
/// clear SttException naming the card when the model is absent (the card is
/// inactive then, so this only surfaces via a manual route).
///
/// `OfflineRecognizer.decode` is a synchronous FFI call that takes seconds
/// per file, and this backend shares the Flutter UI isolate. The recognizer
/// and the punctuator therefore live in [SenseVoiceDecoder]'s dedicated worker
/// isolate, loaded once and reused; the calling isolate only hands over PCM
/// and awaits the text.
class SenseVoiceSttSurface implements SttSurface, SttEngineParams {
  SenseVoiceSttSurface({this.sampleRate = 16000});

  final int sampleRate;

  /// The language hint the recognizer ignores (auto-detect, M7) plus the ITN
  /// flag it always runs with — the params a `[stt-call]` record should show.
  @override
  Map<String, String> get engineParams => {'language': '-', 'use_itn': 'true'};

  @override
  Future<SttResult> transcribePcm(Uint8List pcm16, {int sampleRate = 16000, int channels = 1, String? language}) {
    // SenseVoice is multilingual (zh/en/ja/ko/yue); the language hint is
    // ignored — the model detects per utterance.
    return _transcribe(pcm16, isWav: false, sampleRate: sampleRate);
  }

  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) {
    // Multipart bodies carry a WAV file part; strip the container header.
    return _transcribe(body, isWav: true, sampleRate: 16000);
  }

  Future<SttResult> _transcribe(Uint8List audio, {required bool isWav, required int sampleRate}) async {
    // Model presence and the models root are resolved here: path_provider
    // needs the platform channel, which a worker isolate does not have.
    if (!await isOnDeviceModelDownloaded('local-sensevoice')) {
      throw SttException('sensevoice model not downloaded '
          '(请在供应商卡片里下载 SenseVoice 模型)');
    }
    final root = await modelsRoot();
    final pcm = isWav ? _stripWavHeader(audio) : audio;
    final text = await SenseVoiceDecoder.instance.transcribe(
      pcm16: pcm,
      sampleRate: sampleRate,
      modelRoot: root,
      punctuate: await isOnDeviceModelDownloaded('local-punct'),
    );
    return SttResult(
      text: text,
      segments: text.isEmpty ? const [] : [SttSegment(text: text, start: 0, end: pcm.length ~/ 2 / sampleRate)],
    );
  }
}

/// Owner of the SenseVoice recognizer across calls: one worker isolate,
/// spawned on first use and kept for the life of the process. Requests are
/// served one at a time in arrival order, so a burst of uploads never runs
/// two decodes at once on the device.
class SenseVoiceDecoder {
  SenseVoiceDecoder._();

  static SenseVoiceDecoder? _instance;
  static SenseVoiceDecoder get instance => _instance ??= SenseVoiceDecoder._();

  /// Test seam: replaces the process-wide decoder. `null` restores laziness.
  @visibleForTesting
  static void overrideForTesting(SenseVoiceDecoder? decoder) {
    _instance = decoder;
  }

  SendPort? _commands;
  Isolate? _isolate;
  ReceivePort? _handshake;
  ReceivePort? _replies;
  RawReceivePort? _workerExit;
  RawReceivePort? _workerErrors;
  Completer<SendPort>? _ready;
  int _nextId = 0;
  final Map<int, Completer<String>> _pending = {};
  Future<SendPort>? _starting;

  /// Transcribes [pcm16] (mono, little-endian, [sampleRate]) and restores CJK
  /// punctuation when [punctuate] is on and the `local-punct` model sits
  /// under [modelRoot]. Throws [SttException] when the worker cannot load or
  /// decode.
  Future<String> transcribe({
    required Uint8List pcm16,
    required int sampleRate,
    required String modelRoot,
    required bool punctuate,
  }) async {
    final commands = await _ensureStarted();
    final id = ++_nextId;
    final completer = Completer<String>();
    // Torn down between the await and here: the port nobody reads any more
    // would swallow the request silently.
    if (!identical(_commands, commands)) {
      throw SttException('sensevoice worker gone');
    }
    _pending[id] = completer;
    commands.send([id, pcm16, sampleRate, modelRoot, punctuate]);
    return completer.future;
  }

  /// Kills the worker and fails everything in flight; the next call spawns a
  /// fresh one. For an owner that is shutting down.
  void dispose() => _onWorkerGone('disposed');

  Future<SendPort> _ensureStarted() {
    final existing = _commands;
    if (existing != null) return Future.value(existing);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<SendPort> _start() async {
    final ready = _ready = Completer<SendPort>();
    final handshake = _handshake = ReceivePort();
    handshake.listen((Object? message) {
      if (message is SendPort && !ready.isCompleted) ready.complete(message);
    });
    final exit = RawReceivePort((Object? message) => _onWorkerGone('exited'));
    final errors = RawReceivePort((Object? message) {
      final list = message as List;
      _onWorkerGone('crashed: ${list.first}');
    });
    _workerExit = exit;
    _workerErrors = errors;
    try {
      final isolate = await Isolate.spawn(
        _senseVoiceWorkerEntry,
        handshake.sendPort,
        debugName: 'sensevoice-stt',
        onExit: exit.sendPort,
        onError: errors.sendPort,
      );
      if (!identical(_ready, ready)) {
        // Torn down while spawning: nothing owns this worker any more.
        isolate.kill(priority: Isolate.immediate);
        throw SttException('sensevoice worker did not start: disposed');
      }
      _isolate = isolate;
      // A worker that crashes while loading fails `ready` from its exit
      // port instead of leaving this to time out.
      final commands = await ready.future.timeout(const Duration(seconds: 30));
      final replies = _replies = ReceivePort();
      replies.listen(_onReply);
      commands.send(replies.sendPort);
      _commands = commands;
      return commands;
    } on SttException {
      rethrow;
    } catch (e) {
      _teardown();
      throw SttException('sensevoice worker did not start: $e');
    } finally {
      handshake.close();
      if (identical(_handshake, handshake)) _handshake = null;
    }
  }

  void _onReply(Object? message) {
    final reply = message as List;
    final completer = _pending.remove(reply[0] as int);
    if (completer == null || completer.isCompleted) return;
    if (reply[1] == true) {
      completer.complete(reply[2] as String);
    } else {
      completer.completeError(SttException('sensevoice decode failed: ${reply[2]}'));
    }
  }

  /// The worker died (native crash), was killed, or is being disposed: fail
  /// everything in flight and let the next call spawn a fresh one.
  void _onWorkerGone(String why) {
    final pending = Map.of(_pending);
    _pending.clear();
    _teardown();
    for (final completer in pending.values) {
      if (!completer.isCompleted) completer.completeError(SttException('sensevoice worker $why'));
    }
  }

  /// Forgets the worker: kills it if it still runs, closes every port, and
  /// fails a start that is still waiting for the handshake. Idempotent.
  void _teardown() {
    _commands = null;
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _replies?.close();
    _replies = null;
    _handshake?.close();
    _handshake = null;
    _workerExit?.close();
    _workerExit = null;
    _workerErrors?.close();
    _workerErrors = null;
    final ready = _ready;
    _ready = null;
    if (ready != null && !ready.isCompleted) {
      ready.completeError(SttException('sensevoice worker gone'));
    }
  }
}

/// Worker body: owns the recognizer and the punctuator; loads (or reloads,
/// when the models root changes) on the first request that needs them.
///
/// Messages in: a `SendPort` (where replies go), then
/// `[id, pcm16, sampleRate, modelRoot, punctuate]`.
/// Messages out: `[id, true, text]` or `[id, false, error]`.
void _senseVoiceWorkerEntry(SendPort handshake) {
  final commands = ReceivePort();
  SendPort? replies;
  var bindingsReady = false;
  sherpa.OfflineRecognizer? recognizer;
  String? recognizerRoot;
  sherpa.OfflinePunctuation? punctuator;
  String? punctuatorRoot;
  var punctUnavailable = false;

  commands.listen((Object? message) {
    if (message is SendPort) {
      replies = message;
      return;
    }
    final request = message as List;
    final reply = replies;
    if (reply == null) return;
    final id = request[0] as int;
    try {
      final pcm16 = request[1] as Uint8List;
      final sampleRate = request[2] as int;
      final modelRoot = request[3] as String;
      final punctuate = request[4] as bool;

      if (!bindingsReady) {
        sherpa.initBindings();
        bindingsReady = true;
      }
      if (recognizer == null || recognizerRoot != modelRoot) {
        recognizer?.free();
        recognizer = sherpa.OfflineRecognizer(
          sherpa.OfflineRecognizerConfig(
            model: sherpa.OfflineModelConfig(
              senseVoice: sherpa.OfflineSenseVoiceModelConfig(
                model: '$modelRoot/asr/model.int8.onnx',
                language: '',
                useInverseTextNormalization: true,
              ),
              tokens: '$modelRoot/asr/tokens.txt',
            ),
          ),
        );
        recognizerRoot = modelRoot;
      }
      // The punctuator tracks its own root: a model removed while the
      // recognizer stays loaded must not be reused.
      var punctRoot = punctuate ? modelRoot : null;
      if (punctRoot != null &&
          !kOnDeviceModels['local-punct']!.every((f) => File('$punctRoot/${f.relativePath}').existsSync())) {
        punctRoot = null;
      }
      if (punctuator != null && punctuatorRoot != punctRoot) {
        punctuator?.free();
        punctuator = null;
        punctuatorRoot = null;
        punctUnavailable = false;
      }

      final samples = _pcm16ToFloats(pcm16);
      final stream = recognizer!.createStream();
      stream.acceptWaveform(samples: samples, sampleRate: sampleRate);
      recognizer!.decode(stream);
      var text = recognizer!.getResult(stream).text.trim();
      if (punctRoot != null && !punctUnavailable && needsCjkPunctuation(text)) {
        try {
          punctuator ??= sherpa.OfflinePunctuation(
            config: sherpa.OfflinePunctuationConfig(
              model: sherpa.OfflinePunctuationModelConfig(
                ctTransformer: '$punctRoot/punct/model.int8.onnx',
                debug: false,
              ),
            ),
          );
          punctuatorRoot = punctRoot;
          final punctuated = punctuator!.addPunct(text).trim();
          if (punctuated.isNotEmpty) text = punctuated;
        } catch (_) {
          // Model absent or failing: disable it for good — an unpunctuated
          // transcript beats a per-batch retry.
          punctUnavailable = true;
        }
      }
      reply.send([id, true, text]);
    } catch (e) {
      reply.send([id, false, '$e']);
    }
  });

  handshake.send(commands.sendPort);
}

/// PCM16 little-endian → Float32 [-1, 1].
Float32List _pcm16ToFloats(Uint8List pcm) {
  final count = pcm.length ~/ 2;
  final out = Float32List(count);
  final bd = ByteData.sublistView(pcm);
  for (var i = 0; i < count; i++) {
    out[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return out;
}

/// Strips a canonical 44-byte RIFF header when present.
Uint8List _stripWavHeader(Uint8List bytes) {
  if (bytes.length >= 44 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x41 &&
      bytes[10] == 0x56 &&
      bytes[11] == 0x45) {
    return Uint8List.sublistView(bytes, 44);
  }
  return bytes;
}

/// Re-exported so the WAV helper stays the single wrapping implementation.
WavBytes wrapPcmAsWav(Uint8List pcm, {int sampleRate = 16000, int channels = 1}) =>
    WavBytes.fromPcm(pcm, sampleRate: sampleRate, numChannels: channels);

/// Whether a transcript still wants punctuation restoration: enough CJK
/// text to form a sentence and not one sentence mark yet. SenseVoice often
/// punctuates zh by itself — only bare runs go through the model.
bool needsCjkPunctuation(String text) {
  final cjk = RegExp(r'[\u4e00-\u9fff]').allMatches(text).length;
  return cjk >= 6 && !RegExp(r'[，。！？；：、,.!?;:]').hasMatch(text);
}
