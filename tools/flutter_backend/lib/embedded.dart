import 'dart:io';
import 'dart:typed_data';

import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

import 'src/db.dart';
import 'src/knowledge.dart' show MemoryVectorIndex;
import 'src/provider_router.dart';
import 'src/provider_surfaces.dart';
import 'src/router.dart';
import 'src/store.dart';

export 'src/provider_surfaces.dart';
export 'src/knowledge.dart' show MemoryVectorIndex;
export 'src/llm_client.dart' show LlmException, LlmReply;
export 'src/stt_client.dart' show SttException, SttResult, SttSegment;
export 'src/tts.dart' show TtsRequest;
export 'src/tts_client.dart' show TtsException;

/// The same shelf handler `bin/server.dart` binds, started inside a host
/// process (the 小蜗 Flutter app) instead of a standalone `dart run`.
///
/// Loopback only, and port 0 by default so the OS picks a free one: a host app
/// restart must never collide with its own previous listener, and nothing else
/// on the device or LAN can reach the user's local store.
class LocalBackendServer {
  LocalBackendServer._(this._db, this._server);

  final LocalDb _db;
  final HttpServer _server;

  Uri get uri => Uri(scheme: 'http', host: '127.0.0.1', port: _server.port);

  /// [dbPath] is the caller's to choose: a host app passes a `path_provider`
  /// location, the standalone server passes `FLUTTER_BACKEND_DB`.
  ///
  /// [localStt] maps provider card ids (`local-stt`, `local-whisper`,
  /// `local-sensevoice`, `local-asr-system`) to in-process STT surfaces; [localLlm] maps
  /// `local-llm` to an in-process LLM surface; [localTts] maps the on-device
  /// TTS cards (`local-tts`, `local-tts-sherpa`) to their surfaces;
  /// [localDiar] / [localDenoise] are the `local-diar` / `local-denoise`
  /// surfaces (`/v4/listen` consumes both). Null/empty keeps the harness
  /// behaviour (HTTP worker ports / skipped cards / no capture audio kept).
  static Future<LocalBackendServer> start({
    required String dbPath,
    int port = 0,
    // The app's retention setting, in days; null keeps the stored value (7 when none).
    int? audioRetentionDays,
    Map<String, SttSurface>? localStt,
    Map<String, LlmSurface>? localLlm,
    Map<String, TtsSurface>? localTts,
    EmbedSurface? localEmbed,
    DiarSurface? localDiar,
    DenoiseSurface? localDenoise,
    VoiceprintSurface? localVoiceprint,
    Future<String> Function(String modelId, Uint8List jpeg, String prompt)? localScene,
    MemoryVectorIndex? vectorIndex,
    List<double>? ownerVoiceprint,
  }) async {
    final file = File(dbPath);
    await file.parent.create(recursive: true);
    final db = LocalDb.open(dbPath);
    await db.migrate();
    db.setSetting('booted', DateTime.now().toIso8601String());
    // Kept capture follows the app's retention setting ([audioRetentionDays]);
    // a standalone backend with no setting uses 7. The boot sweep only clears
    // rows past that age. An explicit [audioRetentionDays] replaces the stored
    // one first, which is how the embedded app applies the setting at startup.
    final store = ConversationStore(db);
    if (audioRetentionDays != null) store.setAudioRetentionDays(audioRetentionDays);
    store.sweepConversationAudioNow();

    final server = await shelf_io.serve(
      _handler(
        db,
        localStt: localStt,
        localLlm: localLlm,
        localTts: localTts,
        localEmbed: localEmbed,
        localDiar: localDiar,
        localDenoise: localDenoise,
        localVoiceprint: localVoiceprint,
        localScene: localScene,
        vectorIndex: vectorIndex,
        ownerVoiceprint: ownerVoiceprint,
      ),
      InternetAddress.loopbackIPv4,
      port,
    );
    return LocalBackendServer._(db, server);
  }

  static Handler _handler(
    LocalDb db, {
    Map<String, SttSurface>? localStt,
    Map<String, LlmSurface>? localLlm,
    Map<String, TtsSurface>? localTts,
    EmbedSurface? localEmbed,
    DiarSurface? localDiar,
    DenoiseSurface? localDenoise,
    VoiceprintSurface? localVoiceprint,
    Future<String> Function(String modelId, Uint8List jpeg, String prompt)? localScene,
    MemoryVectorIndex? vectorIndex,
    List<double>? ownerVoiceprint,
  }) => const Pipeline()
      .addMiddleware(logRequests())
      .addMiddleware(_cors())
      .addHandler(
        Api(
          db,
          providers: ProviderRouter(
            db,
            localStt: localStt,
            localLlm: localLlm,
            localTts: localTts,
            localEmbed: localEmbed,
            localDiar: localDiar,
            localDenoise: localDenoise,
            localVoiceprint: localVoiceprint,
            localScene: localScene,
            onFallback: (from, to, error) => print('llm fallback: $from -> $to ($error)'),
          ),
          vectorIndex: vectorIndex,
          ownerVoiceprint: ownerVoiceprint,
        ).handler,
      );

  Future<void> close() async {
    await _server.close(force: true);
    _db.close();
  }
}

Middleware _cors() {
  const h = {'Access-Control-Allow-Origin': '*', 'Access-Control-Allow-Headers': 'Authorization, Content-Type'};
  return (inner) => (req) async {
    if (req.method == 'OPTIONS') {
      return Response.ok('', headers: h);
    }
    final res = await inner(req);
    return res.change(headers: h);
  };
}
