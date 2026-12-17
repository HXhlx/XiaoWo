/// Resolves provider cards + routes into concrete upstream clients.
///
/// Replaces the single-channel hardcodes this backend shipped with: instead of
/// one fixed LLM/STT/TTS upstream, each capability walks its route chain
/// (primary then fallbacks) and uses the first activated channel.
///
/// Protocol coverage is deliberately narrow — OpenAI-compatible chat, multipart
/// transcription, OpenAI `/v1/audio/speech`. Channel-specific protocols (Doubao
/// SAUC websocket, MiniMax `t2a_v2`) are not wired here yet; such a card falls
/// through to the next channel in the chain rather than sending a wrong body.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'db.dart';
import 'embed_client.dart';
import 'llm_client.dart';
import 'provider_catalog.dart';
import 'provider_settings.dart';
import 'stt_client.dart';
import 'provider_surfaces.dart';
import 'tts.dart';
import 'tts_client.dart';

/// A channel in the route chain cannot serve this capability with a protocol
/// this backend implements; the chain moves on to the next channel.
class ProviderUnsupported implements Exception {
  ProviderUnsupported(this.message);
  final String message;
  @override
  String toString() => 'ProviderUnsupported: $message';
}

/// Key storage for provider cards. Keys never enter the settings JSON.
class ProviderKeyStore {
  ProviderKeyStore(this._db);
  final LocalDb _db;

  static String _k(String id) => 'provider_key:$id';
  static String _m(String id) => 'provider_model:$id';
  static String _v(String id) => 'provider_valid:$id';

  /// False only after the key probe failed; absent/true means usable.
  bool isValid(String id) => _db.getSetting(_v(id)) != 'false';

  void setValid(String id, bool valid) => _db.setSetting(_v(id), valid ? 'true' : 'false');

  void clearValid(String id) => _db.db.execute('DELETE FROM settings WHERE key = ?', [_v(id)]);

  String? key(String id) {
    final v = _db.getSetting(_k(id));
    return (v == null || v.isEmpty) ? null : v;
  }

  void setKey(String id, String? key) {
    if (key == null || key.trim().isEmpty) {
      _db.db.execute('DELETE FROM settings WHERE key = ?', [_k(id)]);
      clearValid(id);
      return;
    }
    _db.setSetting(_k(id), key.trim());
  }

  /// On-device model state for `requiresModel` channels. Absent row = not
  /// downloaded = card inactive (nothing was ever fetched).
  Map<String, Object?>? modelState(String id) {
    final v = _db.getSetting(_m(id));
    if (v == null) return null;
    try {
      final parsed = jsonDecode(v);
      return parsed is Map<String, Object?> ? parsed : null;
    } catch (_) {
      return null;
    }
  }

  /// Record the downloaded model for an on-device channel.
  void setModelState(String id, {required String model, required int sizeBytes}) {
    _db.setSetting(_m(id), jsonEncode({'downloaded': true, 'model': model, 'sizeBytes': sizeBytes}));
  }

  void clearModelState(String id) {
    _db.db.execute('DELETE FROM settings WHERE key = ?', [_m(id)]);
  }

  bool modelDownloaded(String id) => modelState(id)?['downloaded'] == true;

  /// A channel is activated when it needs no key (local/edge) or has one,
  /// AND, for on-device model channels, the user has downloaded the model.
  bool activated(String id) {
    final d = descriptorOf(id);
    if (d == null) return false;
    if (d.requiresModel && !modelDownloaded(id)) return false;
    if (!d.requiresKey) return true;
    return key(id) != null && isValid(id);
  }
}

/// One resolved channel for one capability.
class ResolvedChannel {
  ResolvedChannel({
    required this.id,
    required this.base,
    this.endpoint,
    required this.model,
    this.key,
    this.voice = '',
  });

  final String id;
  final String base;
  final String? endpoint;
  final String model;
  final String? key;
  final String voice;
}

class ProviderRouter {
  /// [localStt] maps on-device card ids to in-process surfaces:
  /// `local-stt`, `local-whisper`, `local-sensevoice`, `local-asr-system`.
  /// An absent id (or an empty map, the standalone harness) keeps that card
  /// on its HTTP worker port.
  ProviderRouter(
    this._db, {
    Map<String, SttSurface>? localStt,
    Map<String, LlmSurface>? localLlm,
    Map<String, TtsSurface>? localTts,
    this.localDiar,
    this.localDenoise,
    this.localEmbed,
    this.localVoiceprint,
    this.localScene,
    this.onFallback,
    this.probeKeys = true,
  }) : _keys = ProviderKeyStore(_db),
       localStt = localStt ?? const {},
       localLlm = localLlm ?? const {},
       localTts = localTts ?? const {},
       _settings = ProviderSettings.decode(_db.getSetting(_settingsKey));

  final bool probeKeys;

  static const String _settingsKey = 'provider_settings';

  final LocalDb _db;
  final ProviderKeyStore _keys;

  /// Channel id -> in-process STT surface. STT needs per-card engines
  /// (whisper vs sensevoice).
  final Map<String, SttSurface> localStt;

  /// Channel id -> in-process LLM surface (`local-llm` on phones). An absent
  /// id keeps that card unusable (the chain skips it).
  final Map<String, LlmSurface> localLlm;

  /// Channel id -> in-process TTS surface: `local-tts` (system engine),
  /// `local-tts-sherpa` (neural). An absent id keeps that card on its HTTP
  /// worker port (the standalone harness).
  final Map<String, TtsSurface> localTts;

  /// In-process speaker diarization for the `local-diar` card. Null keeps
  /// `/v4/listen` from storing capture audio at all.
  final DiarSurface? localDiar;

  /// In-process streaming denoiser for the `local-denoise` card. Applied by
  /// `/v4/listen` only while [audioDenoise] is on.
  final DenoiseSurface? localDenoise;

  /// In-process on-device embedding for the `local-embed` card (memory
  /// vector search). Null keeps the zero-vector stub replies.
  final EmbedSurface? localEmbed;

  /// In-process speaker voiceprint extraction for the naming feature: the same
  /// campplus/diar model computes a per-person print from a kept capture slice.
  /// Null keeps the person patient, but no print can be learned/matched.
  final VoiceprintSurface? localVoiceprint;

  VoiceprintSurface? get voiceprintSurface => localVoiceprint;

  /// In-process scene describe for a local multimodal model. Null in the
  /// standalone harness: those cards are skipped and the cloud chain runs.
  /// The prompt is the caller's ([scenePrompt] for one photo, [sheetPrompt]
  /// for a contact sheet) so the surface reuses one engine per model.
  final Future<String> Function(String modelId, Uint8List jpeg, String prompt)? localScene;

  /// Optional observer for LLM chain fallbacks (from-channel, to-channel,
  /// error) — the host wires one line of logging.
  final void Function(String from, String to, Object error)? onFallback;
  ProviderSettings _settings;

  /// Per-channel LLM timeout, from the `llm_timeout_ms` settings row.
  /// Unset/invalid falls back to a 90 s cap so a hung upstream fails closed
  /// instead of holding the SSE chat stream open forever (D-B11-3); an explicit
  /// `<=0` still means no timeout. Each channel's cap is per attempt — the
  /// chain keeps trying the next fallback within its own budget.
  Duration? get llmTimeout {
    final raw = _db.getSetting('llm_timeout_ms');
    final ms = raw == null ? null : int.tryParse(raw);
    if (ms == null) return const Duration(seconds: 90);
    return ms <= 0 ? null : Duration(milliseconds: ms);
  }

  /// `audio_denoise` switch (default off) — shown on the `local-denoise` card.
  bool get audioDenoise => _db.getSetting('audio_denoise') == 'on';

  void setAudioDenoise(bool on) {
    if (on) {
      _db.setSetting('audio_denoise', 'on');
    } else {
      _db.db.execute('DELETE FROM settings WHERE key = ?', ['audio_denoise']);
    }
  }

  /// Switches the card page reads and writes (`GET/PUT /v1/provider/flags`).
  Map<String, bool> flags() => {'audio_denoise': audioDenoise};

  /// `/v4/listen` keeps capture audio only when the `local-diar` card has
  /// its model and a surface was injected — otherwise nothing is stored.
  bool get diarizationActive => localDiar != null && _keys.activated('local-diar');

  /// `/v4/listen` denoises the stream only while the switch is on, a
  /// surface was injected and the `local-denoise` card has its model.
  bool get denoiseActive => audioDenoise && localDenoise != null && _keys.activated('local-denoise');

  ProviderSettings get settings => _settings;
  ProviderKeyStore get keys => _keys;

  void reload() => _settings = ProviderSettings.decode(_db.getSetting(_settingsKey));

  /// Replace settings atomically and persist.
  void save(ProviderSettings next) {
    _db.setSetting(_settingsKey, next.encode());
    _settings = next;
  }

  /// Capabilities a card serves: catalog for built-ins, the card's own set for
  /// custom.
  Set<String> capabilitiesOf(String id) {
    final account = _settings.account(id);
    final d = descriptorOf(id);
    if (account == null || d == null) return const {};
    if (id == 'custom') return account.capabilities;
    return d.capabilities.map((c) => c.name).toSet();
  }

  bool supports(String id, ProviderCapability cap) => capabilitiesOf(id).contains(cap.name);

  /// Channel ids that can serve [cap] right now: card exists, supports the
  /// capability, and is activated. This is the list the "unified channel"
  /// picker shows.
  List<String> activatedFor(ProviderCapability cap) => [
    for (final a in _settings.accounts)
      if (supports(a.id, cap) && _keys.activated(a.id)) a.id,
  ];

  /// Resolve the attempt order for [cap]: primary, then fallbacks, filtered to
  /// usable channels.
  List<ResolvedChannel> resolve(ProviderCapability cap) {
    final out = <ResolvedChannel>[];
    for (final id in _settings.routing.chainFor(cap).chain) {
      if (!supports(id, cap) || !_keys.activated(id)) continue;
      final account = _settings.account(id);
      final d = descriptorOf(id);
      if (account == null || d == null) continue;
      final base = account.baseUrl.trim().isNotEmpty ? account.baseUrl.trim() : d.defaultBase;
      final override = account.endpointOverrides[cap.name]?.trim();
      out.add(
        ResolvedChannel(
          id: id,
          base: base,
          endpoint: (override != null && override.isNotEmpty) ? override : d.defaultEndpoints[cap.name],
          model: account.effectiveModel(cap),
          key: _keys.key(id),
          voice: account.defaultVoice.isNotEmpty ? account.defaultVoice : d.defaultVoice,
        ),
      );
    }
    return out;
  }

  LlmSurface llmSurface() => _RoutingLlm(this);
  SttSurface sttSurface() => _RoutingStt(this);

  /// A whole-clip STT route that reports every recognizer hop to [recordHop]
  /// (M8b). The sync-local-files upload uses this to store each WAL's per-engine
  /// outcome in its job result; every other STT route keeps [sttSurface].
  ///
  /// [skipSystem] starts the chain at the local models (D-B12-3 乙, owner
  /// 2026-12-12): the WAL sync upload leads with `local-sensevoice` like the
  /// live window, rather than the phone's one-shot system recognizer that on
  /// MIUI answers empty on long/near-clipped clips.
  SttSurface sttSurfaceWithLog(SttCallLog recordHop, {bool skipSystem = false}) =>
      _RoutingStt(this, recordHop: recordHop, skipSystem: skipSystem);

  /// STT without the phone's system recognizer: the `/v4/listen` live window
  /// flushes short clips and restarts a recognizer per clip, which the one-shot
  /// system recognizer cannot serve (it would restart every ~6 s). That route
  /// starts at the local models; every other STT route uses [sttSurface].
  SttSurface sttSurfaceNoSystem() => _RoutingStt(this, skipSystem: true);
  TtsSurface ttsSurface() => _RoutingTts(this);
  EmbedSurface embedSurface() => _RoutingEmbed(this);
}

LlmClient _llmClientFor(ResolvedChannel c) {
  final upstream = c.endpoint?.trim().isNotEmpty == true ? _stripChat(c.endpoint!) : c.base;
  if (upstream.trim().isEmpty) {
    throw ProviderUnsupported('${c.id}: no LLM base/endpoint');
  }
  return LlmClient(
    upstream: upstream.trim().replaceAll(RegExp(r'/+$'), ''),
    apiKey: c.key,
    defaultModel: c.model.isEmpty ? 'deepseek-flash' : c.model,
  );
}

/// Accept either a base (`http://h:4000/v1`) or a full chat URL.
String _stripChat(String raw) => raw.replaceAll(RegExp(r'/chat/completions/*$'), '');

SttClient _sttClientFor(ResolvedChannel c) {
  final style = _sttEndpointStyleFor(c.id);
  final upstream = c.endpoint?.trim().isNotEmpty == true ? _stripTranscribe(c.endpoint!) : c.base;
  if (upstream.trim().isEmpty) {
    throw ProviderUnsupported('${c.id}: no STT base/endpoint');
  }
  return SttClient(
    upstream: upstream.trim().replaceAll(RegExp(r'/+$'), ''),
    style: style,
    apiKey: c.key,
    model: c.model,
  );
}

/// Which wire shape a cloud card's ASR speaks (R-07).
///
/// siliconflow and any custom card that enabled ASR speak the OpenAI
/// transcription API (`POST <base>/audio/transcriptions`); every other local
/// worker card (`local-stt`/`local-whisper`/`local-sensevoice`) speaks
/// `POST <base>/v1/transcribe`. minimax, qwen, unisound and doubao declare
/// ASR but their own protocols are not wired here — the chain skips them.
SttEndpointStyle _sttEndpointStyleFor(String id) {
  if (id == 'siliconflow' || id == 'custom') return SttEndpointStyle.openAi;
  return SttEndpointStyle.local;
}

String _stripTranscribe(String raw) => raw.replaceAll(RegExp(r'/(v2/voice-message/|v1/stt/)?transcribe/*$'), '');

TtsClient _ttsClientFor(ResolvedChannel c) {
  final upstream = c.endpoint?.trim().isNotEmpty == true ? _stripSpeech(c.endpoint!) : c.base;
  if (upstream.trim().isEmpty) {
    throw ProviderUnsupported('${c.id}: no TTS base/endpoint');
  }
  return TtsClient(upstream: upstream.trim().replaceAll(RegExp(r'/+$'), ''));
}

String _stripSpeech(String raw) => raw.replaceAll(RegExp(r'/v1/audio/speech/*$'), '');

class _RoutingLlm implements LlmSurface {
  _RoutingLlm(this._router);
  final ProviderRouter _router;

  /// On-device cards serve in-process when the host injected a surface for
  /// that channel id; otherwise the chain skips the card (no HTTP base).
  LlmSurface? _surfaceFor(ResolvedChannel c) => _router.localLlm[c.id];

  String? _model(ResolvedChannel c, String? model) => model ?? (c.model.isEmpty ? null : c.model);

  Future<LlmReply> _completeOn(
    ResolvedChannel c,
    List<Map<String, String>> messages, {
    required String? model,
    required double? temperature,
    required Duration? timeout,
  }) async {
    final surface = _surfaceFor(c);
    if (surface != null) {
      final call = surface.complete(messages, model: model, temperature: temperature);
      return timeout == null ? await call : await call.timeout(timeout);
    }
    final client = _llmClientFor(c);
    try {
      final call = client.complete(messages, model: model, temperature: temperature);
      return timeout == null ? await call : await call.timeout(timeout);
    } finally {
      client.close();
    }
  }

  Stream<String> _streamOn(
    ResolvedChannel c,
    List<Map<String, String>> messages, {
    required String? model,
    required double? temperature,
  }) async* {
    final surface = _surfaceFor(c);
    if (surface != null) {
      yield* surface.stream(messages, model: model, temperature: temperature);
      return;
    }
    final client = _llmClientFor(c);
    try {
      yield* client.stream(messages, model: model, temperature: temperature);
    } finally {
      // Runs on completion, error propagation and stream cancellation —
      // mirroring the complete() finally.
      client.close();
    }
  }

  @override
  Future<LlmReply> complete(List<Map<String, String>> messages, {String? model, double? temperature}) async {
    Object? lastErr;
    final chain = _router.resolve(ProviderCapability.llm);
    final timeout = _router.llmTimeout;
    for (var i = 0; i < chain.length; i++) {
      final c = chain[i];
      try {
        return await _completeOn(c, messages, model: _model(c, model), temperature: temperature, timeout: timeout);
      } catch (e) {
        lastErr = e;
        _noteFallback(chain, i, e);
      }
    }
    throw LlmException('no usable LLM channel: $lastErr', noRoute: chain.isEmpty);
  }

  @override
  Stream<String> stream(List<Map<String, String>> messages, {String? model, double? temperature}) async* {
    Object? lastErr;
    final chain = _router.resolve(ProviderCapability.llm);
    final timeout = _router.llmTimeout;
    for (var i = 0; i < chain.length; i++) {
      final c = chain[i];
      var yielded = false;
      try {
        var events = _streamOn(c, messages, model: _model(c, model), temperature: temperature);
        if (timeout != null) {
          events = events.timeout(
            timeout,
            onTimeout: (sink) => sink.addError(LlmException('${c.id}: llm stream idle > ${timeout.inMilliseconds}ms')),
          );
        }
        await for (final delta in events) {
          yielded = true;
          yield delta;
        }
        return;
      } catch (e) {
        // Bytes already delivered must never replay on another channel —
        // the consumer saw half an answer; switching would duplicate it.
        if (yielded) rethrow;
        lastErr = e;
        _noteFallback(chain, i, e);
      }
    }
    throw LlmException('no usable LLM channel: $lastErr', noRoute: chain.isEmpty);
  }

  void _noteFallback(List<ResolvedChannel> chain, int index, Object error) {
    if (index + 1 >= chain.length) return;
    final cb = _router.onFallback;
    if (cb != null) cb(chain[index].id, chain[index + 1].id, error);
  }
}

class _RoutingStt implements SttSurface {
  _RoutingStt(this._router, {this.skipSystem = false, SttCallLog? recordHop}) : _recordHop = recordHop ?? _noopSttLog;
  final ProviderRouter _router;

  /// One record per recognizer hop (answered / empty / errored), M8b. Defaults
  /// to nothing: only the routes that ask for records (the sync upload) pay the
  /// per-hop cost and produce evidence.
  final SttCallLog _recordHop;

  /// The live window (`/v4/listen`) flushes every ~6 s and starts a recognizer
  /// per clip; the phone's one-shot system recognizer is too slow to start for
  /// that cadence, so that route skips `local-asr-system` and begins at the
  /// local models. Whole-clip routes (voice message, batch upload, the on-device
  /// runner) keep the system-first chain.
  final bool skipSystem;

  /// On-device cards serve in-process when the host injected a surface for
  /// that channel id. `local-whisper` / `local-sensevoice` have no HTTP base —
  /// without a surface the channel is simply unusable (skipped).
  SttSurface? _surfaceFor(ResolvedChannel c) => _router.localStt[c.id];

  Iterable<ResolvedChannel> get _chain sync* {
    for (final c in _router.resolve(ProviderCapability.asr)) {
      if (skipSystem && c.id == 'local-asr-system') continue;
      yield c;
    }
  }

  @override
  Future<SttResult> transcribePcm(Uint8List pcm16, {int sampleRate = 16000, int channels = 1, String? language}) async {
    Object? lastErr;
    // D-B12-2 甲 (owner 2026-12-12): the phone's system recognizer (MIUI 小爱)
    // can answer a clipped near-empty result without an error, which used to be
    // accepted as the answer and then dropped as "转写为空". Treat a silent
    // system reply like a failed hop: fall through to the local models. If the
    // whole chain answers empty, return that empty result (do not throw) so the
    // locked "转写为空" drop rule is unchanged; cloud cards are still reached
    // only when a hop errored, never because the system reply was empty.
    SttResult? emptySystemAnswer;
    for (final c in _chain) {
      final w = Stopwatch()..start();
      try {
        final surface = _surfaceFor(c);
        final result = surface != null
            ? await surface.transcribePcm(pcm16, sampleRate: sampleRate, channels: channels, language: language)
            : await _viaWorker(c, pcm16, sampleRate: sampleRate, channels: channels, language: language);
        w.stop();
        final chars = result.text.trim().runes.length;
        _recordHop(
          SttCallRecord(
            engine: c.id,
            seconds: pcm16.length ~/ 32000,
            ms: w.elapsedMilliseconds,
            result: chars == 0 ? 'empty' : 'text',
            chars: chars,
            engineParams: _engineParams(c),
          ),
        );
        if (chars == 0 && c.id == 'local-asr-system') {
          emptySystemAnswer = result;
          continue;
        }
        return result;
      } catch (e) {
        w.stop();
        _recordHop(
          SttCallRecord(
            engine: c.id,
            seconds: pcm16.length ~/ 32000,
            ms: w.elapsedMilliseconds,
            result: 'error',
            errorType: e.runtimeType.toString(),
            errorMessage: _first200('$e'),
            engineParams: _engineParams(c),
          ),
        );
        lastErr = e;
      }
    }
    if (emptySystemAnswer != null) return emptySystemAnswer;
    throw SttException('no usable STT channel: $lastErr');
  }

  /// Engine parameters the card's surface reports, when it knows them
  /// (SenseVoice: the language hint it ignores plus `use_itn`).
  Map<String, String>? _engineParams(ResolvedChannel c) {
    final s = _surfaceFor(c);
    if (s is! SttEngineParams) return null;
    return (s as SttEngineParams).engineParams;
  }

  Future<SttResult> _viaWorker(
    ResolvedChannel c,
    Uint8List pcm16, {
    required int sampleRate,
    required int channels,
    String? language,
  }) async {
    final client = _sttClientFor(c);
    try {
      return await client.transcribePcm(pcm16, sampleRate: sampleRate, channels: channels, language: language);
    } finally {
      client.close();
    }
  }

  @override
  Future<SttResult> transcribeMultipart(Uint8List body, String contentType) async {
    Object? lastErr;
    for (final c in _chain) {
      final w = Stopwatch()..start();
      try {
        final surface = _surfaceFor(c);
        final result = surface != null
            ? await surface.transcribeMultipart(body, contentType)
            : await _viaWorkerMultipart(c, body, contentType);
        w.stop();
        final chars = result.text.trim().runes.length;
        _recordHop(
          SttCallRecord(
            engine: c.id,
            seconds: 0,
            ms: w.elapsedMilliseconds,
            result: chars == 0 ? 'empty' : 'text',
            chars: chars,
            engineParams: _engineParams(c),
          ),
        );
        return result;
      } catch (e) {
        w.stop();
        _recordHop(
          SttCallRecord(
            engine: c.id,
            seconds: 0,
            ms: w.elapsedMilliseconds,
            result: 'error',
            errorType: e.runtimeType.toString(),
            errorMessage: _first200('$e'),
            engineParams: _engineParams(c),
          ),
        );
        lastErr = e;
      }
    }
    throw SttException('no usable STT channel: $lastErr');
  }

  Future<SttResult> _viaWorkerMultipart(ResolvedChannel c, Uint8List body, String contentType) async {
    final client = _sttClientFor(c);
    try {
      return await client.transcribeMultipart(body, contentType);
    } finally {
      client.close();
    }
  }
}

String _first200(String message) => message.length <= 200 ? message : message.substring(0, 200);

void _noopSttLog(SttCallRecord _) {}

class _RoutingTts implements TtsSurface {
  _RoutingTts(this._router);
  final ProviderRouter _router;

  /// On-device cards serve in-process when the host injected a surface for
  /// that channel id; otherwise the card keeps its HTTP worker port.
  TtsSurface? _surfaceFor(ResolvedChannel c) => _router.localTts[c.id];

  @override
  Future<Uint8List> synthesize(TtsRequest req) async {
    Object? lastErr;
    for (final c in _router.resolve(ProviderCapability.tts)) {
      try {
        final surface = _surfaceFor(c);
        if (surface != null) {
          // voiceId is passed through so a neural surface can read a speaker
          // id from it; the system engine ignores it and picks its default.
          final voice = req.voiceId ?? (c.voice.isEmpty ? null : c.voice);
          return await surface.synthesize(TtsRequest(req.text, voiceId: voice));
        }
        final client = _ttsClientFor(c);
        try {
          final voice = req.voiceId ?? (c.voice.isEmpty ? null : c.voice);
          return await client.synthesize(TtsRequest(req.text, voiceId: voice));
        } finally {
          client.close();
        }
      } catch (e) {
        lastErr = e;
      }
    }
    throw TtsException('no usable TTS channel: $lastErr');
  }
}

/// Embedding route: the on-device surface for the `local-embed` card, the
/// OpenAI `/v1/embeddings` client for cloud cards (siliconflow bge-m3
/// free tier, modelscope, ...).
class _RoutingEmbed implements EmbedSurface {
  _RoutingEmbed(this._router);
  final ProviderRouter _router;

  @override
  Future<List<List<double>>> embed(List<String> texts) async {
    Object? lastErr;
    for (final c in _router.resolve(ProviderCapability.embed)) {
      try {
        if (c.id == 'local-embed') {
          final surface = _router.localEmbed;
          if (surface == null) {
            throw ProviderUnsupported('local-embed: model not installed');
          }
          return await surface.embed(texts);
        }
        final upstream = c.base.trim();
        if (upstream.isEmpty) {
          throw ProviderUnsupported('${c.id}: no embed base');
        }
        final client = EmbedClient(
          upstream: upstream.replaceAll(RegExp(r'/+$'), ''),
          apiKey: c.key,
          model: c.model.isEmpty ? 'BAAI/bge-m3' : c.model,
        );
        try {
          return await client.embed(texts);
        } finally {
          client.close();
        }
      } catch (e) {
        lastErr = e;
      }
    }
    throw EmbedException('no usable embed channel: $lastErr');
  }
}
