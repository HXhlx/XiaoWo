import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/local_backend/on_device_surfaces.dart' show findWhisperModel;
import 'package:omi/local_backend/sensevoice_stt_surface.dart';
import 'package:omi/local_backend/system_asr_surface.dart';
import 'package:omi/models/stt_result.dart';
import 'package:omi/services/on_device/on_device_engine.dart' show OnDeviceBatchResult, OnDeviceWord;
import 'package:omi/services/sockets/local_stt_failure.dart';
import 'package:omi/services/sockets/on_device_whisper_provider.dart';
import 'package:omi/services/sockets/pure_polling.dart';
import 'package:omi/utils/audio/whisper_pcm.dart';
import 'package:omi/utils/logger.dart';

/// The live on-device engine for Settings › Transcription › This phone, chosen
/// per flush window.
///
/// Owner decision 2026-12-09: default to SenseVoice (shared with the embedded
/// backend's recognizer and model); keep an explicitly picked whisper size; fall
/// back to whisper when SenseVoice is not downloaded but a whisper model is, or
/// on a low-memory phone (whisper.cpp is the lighter live engine). iOS is not
/// covered here — it uses Apple's recognizer.
enum LiveAsrEngine { system, senseVoice, whisper }

/// Live on-device state the engine choice depends on.
@immutable
class LiveAsrState {
  const LiveAsrState({
    required this.pickedWhisperSize,
    required this.senseVoiceDownloaded,
    this.whisperModelPath,
    this.lowMemory = false,
    this.systemAvailable = false,
  });

  /// The persisted on-device whisper size ('' or 'tiny' means not explicitly picked).
  final String pickedWhisperSize;
  final bool senseVoiceDownloaded;
  final String? whisperModelPath;
  final bool lowMemory;

  /// Android 13+ with a registered system recognizer and the mic permission:
  /// the phone can recognize a whole clip with its own engine, no download.
  final bool systemAvailable;
}

/// Decides which engine "This phone" uses for the next flush window.
///
/// Order (system → local model): an explicitly picked whisper size always keeps
/// whisper; a whole clip ([preferSystem]) with the system recognizer available
/// uses it; a low-memory phone falls back to whisper; otherwise SenseVoice when
/// downloaded, whisper when only whisper is present, and SenseVoice as the
/// default to set up. A ~5 s live window passes [preferSystem] false — the
/// one-shot system recognizer restarts too slowly for that cadence.
@visibleForTesting
LiveAsrEngine chooseLiveEngine(LiveAsrState state, {bool preferSystem = false}) {
  final explicitlyPicked = state.pickedWhisperSize.isNotEmpty && state.pickedWhisperSize != 'tiny';
  if (explicitlyPicked) return LiveAsrEngine.whisper;
  if (preferSystem && state.systemAvailable) return LiveAsrEngine.system;
  if (state.lowMemory) return LiveAsrEngine.whisper;
  if (state.senseVoiceDownloaded) return LiveAsrEngine.senseVoice;
  if (state.whisperModelPath != null) return LiveAsrEngine.whisper;
  return LiveAsrEngine.senseVoice;
}

/// The whisper size the reader persisted for this phone, or '' when unpicked.
String _pickedWhisperSize(SharedPreferencesUtil prefs) {
  final config = prefs.customSttConfig;
  return config.model?.trim() ?? '';
}

Future<LiveAsrState> _defaultResolveState() async {
  final sv = await isOnDeviceModelDownloaded('local-sensevoice');
  final whisper = await findWhisperModel(await modelsRoot());
  return LiveAsrState(
    pickedWhisperSize: _pickedWhisperSize(SharedPreferencesUtil()),
    senseVoiceDownloaded: sv,
    whisperModelPath: whisper,
    lowMemory: await _isLowMemory(),
    systemAvailable: await _systemRecognizerAvailable(),
  );
}

/// Android 13+ with a registered recognition service and the mic permission;
/// false everywhere else (iOS has no `com.omi/system_asr`, desktop has no
/// recognizer). The native plugin checks the API level and availability again,
/// so a false positive here only costs one thrown call the chain falls through.
Future<bool> _systemRecognizerAvailable() async {
  if (!Platform.isAndroid) return false;
  if (!await Permission.microphone.isGranted) return false;
  try {
    return await SystemAsrSurface().available();
  } catch (_) {
    return false;
  }
}

/// SenseVoice is a ~228 MiB model plus its working set; on a phone below the
/// live-path low-spec bar (the same <3.5 GB threshold Settings › Transcription
/// warns on before switching to on-device) whisper.cpp is the lighter live
/// engine.
Future<bool> _isLowMemory() async {
  try {
    final memInfo = await File('/proc/meminfo').readAsString();
    final line = memInfo.split('\n').firstWhere((l) => l.startsWith('MemTotal:'), orElse: () => '');
    if (line.isEmpty) return false;
    final parts = line.split(RegExp(r'\s+'));
    if (parts.length < 2) return false;
    final kb = int.tryParse(parts[1]);
    if (kb == null) return false;
    return (kb / 1024 / 1024) < 3.5;
  } catch (_) {
    return false;
  }
}

/// Live "This phone" STT provider. Each ~5 s polling window is transcribed as a
/// whole by the chosen engine: SenseVoice through the process-wide
/// [SenseVoiceDecoder] (the same worker isolate the embedded backend uses, so
/// only one recognizer loads) or whisper.cpp via [OnDeviceWhisperProvider].
///
/// SenseVoice often returns only a punctuation mark for a window with no
/// speech; such a result is treated as empty (nothing is emitted, but the audio
/// clock still advances). Model presence is resolved per window, so a model that
/// downloads mid-session is picked up on the next flush.
class OnDeviceLiveProvider implements ISttProvider, RecoverableLocalSttProvider {
  OnDeviceLiveProvider({
    this.language,
    Future<LiveAsrState> Function()? resolveState,
    LiveAsrEngine Function(LiveAsrState state)? choose,
    this.preferSystem = false,
    MethodChannel? systemChannel,
  })  : _resolveState = resolveState ?? _defaultResolveState,
        _choose = choose ?? chooseLiveEngine,
        _system = SystemAsrSurface(channel: systemChannel ?? const MethodChannel('com.omi/system_asr'));

  /// Language for the whisper fallback ('' / 'multi' lets whisper auto-detect).
  final String? language;
  final bool preferSystem;
  final SystemAsrSurface _system;
  final Future<LiveAsrState> Function() _resolveState;
  final LiveAsrEngine Function(LiveAsrState state) _choose;

  OnDeviceWhisperProvider? _whisper;
  String? _whisperPath;

  @override
  Future<SttTranscriptionResult?> transcribe(Uint8List audioData, {double audioOffsetSeconds = 0}) async {
    final state = await _resolveState();
    // An injected [choose] (tests) owns the decision when present; the default
    // chooser adds the system step only for whole clips ([preferSystem]).
    final engine = _choose == chooseLiveEngine ? chooseLiveEngine(state, preferSystem: preferSystem) : _choose(state);
    switch (engine) {
      case LiveAsrEngine.system:
        // The system recognizer remains flaky on MIUI (D-B6c-1): a failure there
        // must never end the group. Log why and re-run the same clip on the next
        // engine (SenseVoice, then whisper) rather than let SttException abort.
        try {
          return await _transcribeSystem(audioData, audioOffsetSeconds);
        } catch (error) {
          Logger.warning('system recognizer failed, falling back to the local model: $error');
          return _transcribeLocal(state, audioData, audioOffsetSeconds);
        }
      case LiveAsrEngine.senseVoice:
        return _transcribeSenseVoice(audioData, audioOffsetSeconds);
      case LiveAsrEngine.whisper:
        final whisper = await _ensureWhisper(state.whisperModelPath);
        if (whisper == null) throw const LocalSttFailure('model_missing');
        return whisper.transcribe(audioData, audioOffsetSeconds: audioOffsetSeconds, language: _whisperLanguage());
    }
  }

  /// Local fallback after a system-recognizer failure: SenseVoice when its model
  /// is present, else the whisper model if one is on disk, else rethrow so the
  /// caller records the miss (no model is the setup state, not a crash).
  Future<SttTranscriptionResult?> _transcribeLocal(LiveAsrState state, Uint8List audio, double offset) async {
    if (state.senseVoiceDownloaded) return _transcribeSenseVoice(audio, offset);
    final whisper = await _ensureWhisper(state.whisperModelPath);
    if (whisper == null) throw const LocalSttFailure('model_missing');
    return whisper.transcribe(audio, audioOffsetSeconds: offset, language: _whisperLanguage());
  }

  Future<SttTranscriptionResult?> _transcribeSystem(Uint8List audio, double offset) async {
    final result = await _system.transcribePcm(audio, sampleRate: 16000, language: language);
    final cleaned = result.text.trim();
    final duration = result.segments.isEmpty ? _isWavSeconds(audio) : result.segments.last.end;
    if (cleaned.isEmpty || cleaned.replaceAll(RegExp(r'[\p{P}\s]+', unicode: true), '').isEmpty) {
      return SttTranscriptionResult(audioEndSeconds: offset + duration);
    }
    return SttTranscriptionResult(
      segments: [
        SttSegment(text: cleaned, start: offset, end: offset + duration, speakerId: 0, sttProvider: 'on_device:system')
      ],
      rawText: cleaned,
      audioEndSeconds: offset + duration,
    );
  }

  double _isWavSeconds(Uint8List wav) {
    if (wav.length < 44) return wav.length / 2 / 16000;
    return (wav.length - 44) / 2 / 16000;
  }

  String _whisperLanguage() {
    final lang = language?.trim() ?? '';
    if (lang.isEmpty || lang == 'multi') return '';
    return lang;
  }

  Future<OnDeviceWhisperProvider?> _ensureWhisper(String? path) async {
    if (path == null) return null;
    if (_whisper != null && _whisperPath == path) return _whisper;
    final provider = OnDeviceWhisperProvider(modelPath: path, language: 'multi');
    _whisper = provider;
    _whisperPath = path;
    return provider;
  }

  Future<SttTranscriptionResult?> _transcribeSenseVoice(Uint8List audio, double offset) async {
    final root = await modelsRoot();
    // The polling transcoder always hands over a WAV container; normalize it to
    // SenseVoice's 16 kHz mono PCM (resampling an 8 kHz source) and drop the header.
    final normalized = WhisperPcm.normalize(audio);
    final pcm = stripWavHeader(normalized.wav);
    final text = await SenseVoiceDecoder.instance.transcribe(
      pcm16: pcm,
      sampleRate: 16000,
      modelRoot: root,
      punctuate: await isOnDeviceModelDownloaded('local-punct'),
    );
    final cleaned = text.trim();
    final duration = normalized.duration;
    // Only punctuation or whitespace is the same as no content: advance the
    // clock but emit nothing.
    if (cleaned.isEmpty || cleaned.replaceAll(RegExp(r'[\p{P}\s]+', unicode: true), '').isEmpty) {
      return SttTranscriptionResult(audioEndSeconds: offset + duration);
    }
    return SttTranscriptionResult(
      segments: [
        SttSegment(
            text: cleaned, start: offset, end: offset + duration, speakerId: 0, sttProvider: 'on_device:sense_voice'),
      ],
      rawText: cleaned,
      audioEndSeconds: offset + duration,
    );
  }

  @override
  Future<bool> isReadyToRetry() async {
    final state = await _resolveState();
    switch (chooseLiveEngine(state, preferSystem: preferSystem)) {
      case LiveAsrEngine.system:
        return state.systemAvailable;
      case LiveAsrEngine.senseVoice:
        return state.senseVoiceDownloaded;
      case LiveAsrEngine.whisper:
        return state.whisperModelPath != null;
    }
  }

  @override
  void dispose() {
    _whisper?.dispose();
    _whisper = null;
    _whisperPath = null;
    // The SenseVoice recognizer is process-wide and shared with the embedded
    // backend (SenseVoiceDecoder.instance); one live socket must not tear it
    // down out from under the other.
  }
}

/// One WAV chunk → words for the on-device runner's 此手机 phone-mic path. Reuses
/// the exact engine choice the live route makes ([chooseLiveEngine]: SenseVoice by
/// default, whisper when explicitly picked / low memory / SenseVoice missing), so
/// the runner never opens a second recognizer or downloads a sherpa SenseVoice copy.
/// Segments become words at their own times so the conversation timeline is kept.
Future<OnDeviceBatchResult> transcribePhoneMicWav(
  OnDeviceLiveProvider provider,
  Uint8List wav,
  String language,
) async {
  final result = await provider.transcribe(wav);
  final segments = result?.segments ?? const <SttSegment>[];
  final words = [
    for (final s in segments)
      if (s.text.replaceAll(RegExp(r'[\p{P}\s]+', unicode: true), '').isNotEmpty)
        OnDeviceWord(s.text.trim(), s.start, s.end),
  ];
  final engine = segments.isNotEmpty ? segments.first.sttProvider : null;
  return OnDeviceBatchResult(
      engine: engine?.replaceFirst('on_device:', '') ?? 'on_device', text: result?.rawText ?? '', words: words);
}

/// Strips a canonical 44-byte RIFF WAV header when present, leaving raw PCM.
@visibleForTesting
Uint8List stripWavHeader(Uint8List bytes) {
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
