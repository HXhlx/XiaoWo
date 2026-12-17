import 'dart:async';
import 'dart:convert';
import 'dart:io' show stderr;
import 'dart:math' show sqrt;
import 'dart:typed_data';

import 'package:shelf/shelf.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:uuid/uuid.dart';

import 'chat.dart';
import 'conversation.dart';
import 'conversation_merge.dart';
import 'db.dart';
import 'device_tools.dart';
import 'diarization.dart';
import 'extra_routes.dart';
import 'knowledge.dart';
import 'llm_client.dart';
import 'mcp_client.dart';
import 'openai_tools.dart';
import 'pipeline.dart';
import 'provider_catalog.dart';
import 'provider_discovery.dart';
import 'provider_router.dart';
import 'provider_settings.dart';
import 'provider_surfaces.dart';
import 'scene_vision.dart';
import 'semantic_index.dart';
import 'store.dart';
import 'stt_client.dart';
import 'sync_local_files.dart';
import 'tts.dart';
import 'tts_client.dart';
import 'user_store.dart';
import 'voiceprints.dart';

const _uuid = Uuid();

/// A glass photo waiting for its contact-sheet batch: [imageB64] holds the
/// reassembled photo, [photoId] is already announced to the client via the
/// `photo_processing` event, and [conversationId] is read at flush time so a
/// late `client_conversation_id` rekey still lands the photo on the right row.
class _PendingPhoto {
  _PendingPhoto({
    required this.channel,
    required this.imageB64,
    required this.tempId,
    required this.photoId,
    required this.capturedAt,
    required this.conversationId,
  });

  final WebSocketChannel channel;
  final String imageB64;
  final String tempId;
  final String photoId;
  final DateTime? capturedAt;
  final String Function() conversationId;
}

/// First-party app catalog served to both clients in the local build. The
/// marketplace is offline, so apps comes from this small seeded list (matching
/// 小蜗 category shapes) instead of a store network call.
const List<Map<String, dynamic>> _localApps = [
  {
    'id': 'meeting_summarizer',
    'name': '会议纪要',
    'category': 'productivity',
    'author': '小蜗',
    'description': '自动生成会议纪要、行动项与待办。',
    'image': '',
    'capabilities': ['conversation_processing'],
    'enabled': true,
    'approved': true,
    'official': true,
    'installs': 0,
  },
  {
    'id': 'persona-小蜗管家',
    'name': '小蜗管家',
    'category': 'persona',
    'author': '小蜗',
    'description': '贴在身边的管家：日程提醒、待办与家居控制入口。',
    'image': '',
    'capabilities': ['persona'],
    'enabled': true,
    'approved': true,
    'official': true,
    'installs': 0,
  },
];

/// Single local user. Any Firebase-shaped Bearer maps here.
const kLocalUserId = 'local-dev-user';

/// Routes so far. Each new domain adds a branch; unknown paths fall
/// through to a JSON 404 that mimics FastAPI's `{"detail": "Not Found"}`.
class Api {
  Api(
    this._db, {
    TtsSurface? tts,
    SttSurface? stt,
    LlmSurface? llm,
    ProviderRouter? providers,
    MemoryVectorIndex? vectorIndex,
    Duration? deviceToolTimeout,
    Duration? chatKeepAlive,
    McpConnector? mcpConnector,
    OpusFrameDecoderFactory? opusDecoderFactory,
    this._ownerVoiceprint,
  }) : _conversations = ConversationStore(_db),
       _chat = ChatStore(_db),
       _knowledge = KnowledgeStore(_db, vectorIndex: vectorIndex),
       _semanticIndex = ConversationSemanticIndex(_db),
       _voiceprints = VoiceprintStore(_db),
       _deviceToolTimeout = deviceToolTimeout ?? _deviceToolTimeoutDefault,
       _chatKeepAliveInterval = chatKeepAlive ?? _chatTurnKeepAlive,
       _opusDecoderFactory = opusDecoderFactory ?? defaultOpusFrameDecoderFactory,
       _sttInjected = stt != null,
       _injectedOpusDecoder = opusDecoderFactory != null {
    // Seed the persisted app rows (enable flags) and expose the catalog to the
    // pipeline's app runs and the wire's suggested-apps list.
    for (final app in _localApps) {
      _conversations.upsertAppRow(
        app['id'] as String,
        name: app['name'] as String,
        description: app['description'] as String,
        enabled: app['enabled'] as bool? ?? false,
      );
    }
    _conversations.appCatalog = [for (final a in _localApps) Map<String, dynamic>.from(a)];
    // Provider cards own the upstream choice: every client call routes through
    // the card/route chain instead of a single hardcoded upstream.
    final router = providers ?? ProviderRouter(_db);
    _providers = router;
    _tts = tts ?? router.ttsSurface();
    _stt = stt ?? router.sttSurface();
    // The live routes (`/v4/listen` ~6 s flushes, `/v2/voice-message/
    // transcribe-stream` ~4 s batches) restart a recognizer per short clip;
    // the phone's one-shot system recognizer is too slow to start for that
    // cadence, so they skip `local-asr-system` and start at the local models.
    // An injected [stt] (tests) serves every route unchanged.
    _liveStt = stt ?? router.sttSurfaceNoSystem();
    _llm = llm ?? router.llmSurface();
    _pipeline = ConversationPipeline(
      conversations: _conversations,
      knowledge: _knowledge,
      llm: _llm,
      embed: _providers.embedSurface(),
    );
    _users = UserStore(_db, llm: llm ?? router.llmSurface());
    _extra = ExtraRoutes(
      conversations: _conversations,
      knowledge: _knowledge,
      users: _users,
      llm: _llm,
      embed: _providers.embedSurface(),
      semanticIndex: _semanticIndex,
      voiceprints: _voiceprints,
      voiceprintSurface: _providers.localVoiceprint,
      mcpConnector: mcpConnector,
    );
  }

  final LocalDb _db;
  final ConversationStore _conversations;
  final ChatStore _chat;
  final KnowledgeStore _knowledge;
  final ConversationSemanticIndex _semanticIndex;
  final VoiceprintStore _voiceprints;
  late final UserStore _users;
  late final TtsSurface _tts;
  late final SttSurface _stt;

  /// Whether a test injected [_stt] (so [Api] should not also log it for sync).
  final bool _sttInjected;

  /// STT for the short-clip live flush routes, which skip `local-asr-system`.
  late final SttSurface _liveStt;
  late final LlmSurface _llm;
  late final ProviderRouter _providers;
  late final ConversationPipeline _pipeline;
  late final ExtraRoutes _extra;

  /// Device tool calls awaiting the client's POSTed result. Shared by
  /// `/v2/messages` (registration) and `/v2/messages/device-tool/{id}/result`.
  final PendingDeviceTools _pendingTools = PendingDeviceTools();
  final Duration _deviceToolTimeout;
  final Duration _chatKeepAliveInterval;

  /// The owner's normalized voiceprint (the app's `voiceprint/owner.json`),
  /// threaded in at construction. Null when the app never recorded one. Used to
  /// decide which phone-mic segment is the owner — with no print, nobody is
  /// (D-B7b-1). It never enters the person voiceprint store.
  final List<double>? _ownerVoiceprint;

  /// Opus->PCM16 seam for the WAL upload lane. The default touches the native
  /// opus library, so it is only constructed inside the factory — never here.
  final OpusFrameDecoderFactory _opusDecoderFactory;

  /// A test injected [OpusFrameDecoderFactory]: the WAL lane then decodes on
  /// this isolate, since an injected closure cannot cross an isolate boundary.
  /// Production decodes in a worker (`decodeWalAudioInWorker`).
  final bool _injectedOpusDecoder;

  Handler get handler => (Request req) async {
    final path = req.url.path;
    // ---- live transcription websocket: /v4/listen (+ web alias) ----
    if (path == 'v4/listen' || path == 'v4/web/listen') {
      return _listenSocket(req);
    }
    if (path == 'v2/voice-message/transcribe-stream') {
      return _transcribeStreamSocket(req);
    }
    try {
      final res = await _dispatch(req);
      if (res.statusCode == 404) {
        // Param routes that named a static sub-resource (ids, canonical,
        // live, reorder, …) fall here; the long-tail table claims them.
        final extra = await _extra.handle(req, () => _body(req));
        if (extra != null) return extra;
      }
      return res;
    } catch (e) {
      return _json({'detail': 'Internal error: $e'}, status: 500);
    }
  };

  /// `/v4/listen`: client streams PCM16/other audio frames; the server batches
  /// them and transcribes through the local worker, emitting 小蜗's segment
  /// array frames (`[{text,start,end,speaker,is_user}]`). Finalization happens
  /// when the client sends `{'type':'finalization_reason'...}` or closes.
  ///
  /// Two per-connection processors ride along, each inert unless its card is
  /// active: the stream can run through a streaming denoiser (`local-denoise`,
  /// switch on the card), and the whole capture can be kept in the store so
  /// finalize can diarize it (`local-diar`).
  Future<Response> _listenSocket(Request req) async {
    final q = req.url.queryParameters;
    final sampleRate = int.tryParse(q['sample_rate'] ?? '') ?? 16000;
    final language = q['language'];
    final handler = webSocketHandler((WebSocketChannel channel, _) {
      final pcm = BytesBuilder(copy: false);
      final queryConversationId = (q['client_conversation_id'] ?? '').trim();
      var conversationId = queryConversationId.isNotEmpty ? queryConversationId : _uuid.v4();
      // True once the id is the client's: only such an id can reach
      // finalize, so only then is keeping the capture worth the storage.
      var conversationIdKnown = queryConversationId.isNotEmpty;
      var lastStart = 0.0;
      final images = ImageChunkAssembler();
      // Live segments, persisted as each batch lands so the kept capture's
      // conversation carries its transcript (the app's end-of-recording POST
      // mints the row from the kept audio, and the pipeline reads this).
      final liveSegments = <TranscriptSegment>[];

      // Diarization scratch: the whole capture, flushed to the store every
      // 10s. Capped at 30 minutes of audio — past that the tail is dropped
      // and late segments simply keep their live label.
      final diar = _providers.diarizationActive;
      final diarPcm = BytesBuilder(copy: false);
      var diarBytes = 0;
      final diarWindow = sampleRate * 2 * 10;
      final diarCap = sampleRate * 2 * 1800;
      void keepForDiarization(Uint8List bytes) {
        if (!diar || diarBytes >= diarCap) return;
        diarPcm.add(bytes);
        diarBytes += bytes.length;
        if (diarPcm.length >= diarWindow) {
          _conversations.appendConversationAudio(conversationId, diarPcm.takeBytes(), sampleRate: sampleRate);
        }
      }

      // Denoiser: one stateful session per connection, created on first use.
      // A session that fails is abandoned for the rest of the capture — the
      // raw chunks keep the stream flowing.
      DenoiseSession? denoiser;
      var denoiseBroken = false;
      Uint8List denoise(Uint8List bytes) {
        if (denoiseBroken) return bytes;
        final surface = _providers.localDenoise;
        if (!_providers.denoiseActive || surface == null) return bytes;
        try {
          return (denoiser ??= surface.create()).process(bytes, sampleRate: sampleRate);
        } catch (_) {
          denoiseBroken = true;
          return bytes;
        }
      }

      Future<void> flush() async {
        if (pcm.length < sampleRate * 2 * 0.5) return; // <0.5s: nothing useful
        final bytes = pcm.takeBytes();
        // STT and the diarization buffer see the same bytes, so segment
        // times and speaker spans share one timeline. Both happen before
        // the first await: the stored audio must never lag a close.
        final clean = denoise(bytes);
        keepForDiarization(clean);
        try {
          final result = await _liveStt.transcribePcm(clean, sampleRate: sampleRate, language: language);
          final segs = <Map<String, dynamic>>[];
          for (final s in result.segments) {
            segs.add({
              'text': s.text,
              'start': lastStart + s.start,
              'end': lastStart + s.end,
              'speaker': 'SPEAKER_00',
              'is_user': true,
            });
          }
          if (segs.isNotEmpty) {
            liveSegments.addAll([
              for (final s in result.segments)
                TranscriptSegment(
                  text: s.text,
                  isUser: true,
                  start: lastStart + s.start,
                  end: lastStart + s.end,
                  speaker: 'SPEAKER_00',
                ),
            ]);
            _conversations.replaceSegments(conversationId, liveSegments);
            lastStart = segs.last['end'] as double;
            channel.sink.add(jsonEncode(segs));
          }
        } on SttException {
          // worker unavailable: keep the collector alive, no frames this batch.
        }
      }

      // Contact-sheet batching (upstream omi's video-lane shape): photos
      // arrive as a burst of near-identical frames, so N one-image vision
      // calls become one call over a numbered grid — fewer forward passes,
      // less battery, one shared prompt prefix. The batch flushes when full,
      // when its window expires, or when the capture stops.
      final sheetQueue = <_PendingPhoto>[];
      Timer? sheetTimer;
      // shortcut: 4 photos / 12s trades describe latency for battery; a
      // faster-feeling live lane wants 2/6s, a longer-wearing one 6/30s.
      const sheetMaxPhotos = 4;
      const sheetWindow = Duration(seconds: 12);

      Future<void> flushSheet() async {
        sheetTimer?.cancel();
        sheetTimer = null;
        if (sheetQueue.isEmpty) return;
        final batch = List.of(sheetQueue);
        sheetQueue.clear();
        try {
          final sheet = buildContactSheet([for (final photo in batch) base64Decode(photo.imageB64)]);
          final reply = await describeSceneOnChain(
            _providers,
            base64Encode(sheet),
            prompt: sheetPrompt(batch.length),
            maxTokens: 150 * batch.length,
          );
          final parsed = parseSheetDescriptions(reply);
          for (var i = 0; i < batch.length; i++) {
            final description = parsed[i + 1];
            if (description != null) {
              await _finishPhoto(batch[i], description, description.isEmpty);
            } else {
              await _describePhotoAlone(batch[i]); // a skipped cell: that photo alone
            }
          }
          return;
        } catch (e) {
          // The sheet call failed (no vision channel, bad JPEG): each photo
          // still gets the one-image treatment, so the capture is never
          // worse off than the unbatched path.
          stderr.writeln('[vision] contact sheet failed: $e');
        }
        for (final photo in batch) {
          await _describePhotoAlone(photo);
        }
      }

      void queuePhoto(_PendingPhoto photo) {
        sheetQueue.add(photo);
        if (sheetQueue.length >= sheetMaxPhotos) {
          unawaited(flushSheet());
          return;
        }
        sheetTimer ??= Timer(sheetWindow, () => unawaited(flushSheet()));
      }

      channel.stream.listen(
        (Object? frame) async {
          if (frame is List<int>) {
            pcm.add(frame);
            if (pcm.length >= sampleRate * 2 * 6) {
              await flush(); // bounded batch (≤6s) to keep latency low
            }
            return;
          }
          if (frame is String) {
            Map<String, dynamic>? msg;
            try {
              msg = jsonDecode(frame) as Map<String, dynamic>;
            } catch (_) {
              return;
            }
            final type = msg['type']?.toString();
            if (type == 'image_chunk') {
              final image = images.add(msg);
              if (image != null) {
                final tempId = msg['id']! as String;
                final capturedAt = msg['captured_at'];
                final photo = _PendingPhoto(
                  channel: channel,
                  imageB64: image,
                  tempId: tempId,
                  photoId: _uuid.v4(),
                  capturedAt: capturedAt is int ? DateTime.fromMillisecondsSinceEpoch(capturedAt) : null,
                  conversationId: () => conversationId,
                );
                // The client learns the id now, so the UI can show the
                // photo as processing while its description waits for the
                // sheet batch.
                try {
                  channel.sink.add(jsonEncode(photoProcessingEvent(photo.tempId, photo.photoId)));
                } catch (_) {
                  return; // socket gone: nobody is waiting for this photo
                }
                queuePhoto(photo);
              }
            }
            if (type == 'stop' || type == 'finalization_reason' || (msg['finalization_reason'] != null)) {
              await flush();
              await flushSheet();
              channel.sink.add(
                jsonEncode({'type': 'conversation_processing_completed', 'conversation_id': conversationId}),
              );
            }
            final lateId = msg['client_conversation_id'];
            if (lateId is String && lateId.isNotEmpty) {
              // The id arrived after audio landed under the placeholder:
              // move the rows so finalize finds them under the real id.
              if (!conversationIdKnown) {
                _conversations.rekeyConversationAudio(conversationId, lateId);
                _conversations.rekeyPhotos(conversationId, lateId);
                _conversations.rekeySegments(conversationId, lateId);
              }
              conversationId = lateId;
              conversationIdKnown = true;
            }
          }
        },
        onDone: () async {
          await flush();
          await flushSheet();
          if (diar && diarPcm.isNotEmpty && conversationIdKnown) {
            _conversations.appendConversationAudio(conversationId, diarPcm.takeBytes(), sampleRate: sampleRate);
          }
          // A server-minted id never reaches finalize; the rows stay for the
          // retention window rather than being dropped on close.
          denoiser?.free();
          await channel.sink.close();
        },
      );
    });
    return handler(req);
  }

  /// Glass photo path, batched into contact sheets (see `flushSheet` in
  /// `_listenSocket`). `_describePhotoAlone` is the per-photo fallback — a
  /// sheet cell the reply skipped, or the whole sheet call failing — and
  /// keeps the exact one-image behaviour the unbatched path had. The
  /// `photo_processing` event was already sent when the photo was queued,
  /// so neither method repeats it.
  Future<void> _describePhotoAlone(_PendingPhoto photo) async {
    String description;
    var discarded = false;
    try {
      description = await describeSceneOnChain(_providers, photo.imageB64);
      discarded = description.isEmpty;
    } catch (_) {
      description = sceneDescribeFailed;
      discarded = true;
    }
    await _finishPhoto(photo, description, discarded);
  }

  /// Store one described photo and emit its `photo_described` event.
  /// [capturedAt] — the frame's `captured_at`, when the client sent one —
  /// lands as the stored `created_at` so the photo keeps its capture instant
  /// instead of the describe-completion instant.
  Future<void> _finishPhoto(_PendingPhoto photo, String description, bool discarded) async {
    _conversations.appendPhoto(photo.conversationId(), {
      'id': photo.photoId,
      'base64': photo.imageB64,
      'description': description,
      'discarded': discarded,
      'content_type': 'image/jpeg',
      'created_at': (photo.capturedAt ?? DateTime.now()).toIso8601String(),
    });
    try {
      photo.channel.sink.add(jsonEncode(photoDescribedEvent(photo.photoId, description, discarded: discarded)));
    } catch (_) {}
  }

  /// Speaker labels for a finalized live capture: the whole-capture audio
  /// `/v4/listen` kept for this conversation goes through the diarizer, the
  /// spans are matched to the transcript by time overlap, and the labels
  /// land in `transcript_segments.speaker`. Best-effort — no kept audio
  /// (desktop `from-segments`, card off), a diarizer error or an empty
  /// result leaves the transcript as it is; the pipeline runs either way.
  /// The kept audio stays for the retention window; only the conversation
  /// delete or the age sweep removes it.
  Future<void> _applyDiarization(String conversationId) async {
    final audio = _conversations.conversationAudio(conversationId);
    if (audio == null) return;
    try {
      final surface = _providers.localDiar;
      if (surface != null && _providers.diarizationActive) {
        final spans = await surface.diarize(audio.pcm, sampleRate: audio.sampleRate);
        final segments = _conversations.segments(conversationId);
        if (segments.isNotEmpty && spans.isNotEmpty) {
          _conversations.applySpeakerLabels(conversationId, matchSpeakers(segments, spans));
        }
      }
    } catch (_) {
      // Diarization is an enhancement: never block the pipeline.
    }
    _conversations.sweepConversationAudioNow();
  }

  /// Semantic index for one conversation: embeds its title/overview/transcript
  /// when the on-device engine is present and the content changed. Never throws
  /// — no model leaves the conversation unindexed and search falls back to
  /// keyword. Called after any write that can change the searchable text.
  Future<void> _indexConversation(String conversationId) async {
    try {
      final conv = _conversations.get(conversationId);
      if (conv == null) return;
      final text = _conversationText(conv);
      await _semanticIndex.reindex(text, embed: _embedOrNull());
    } catch (_) {
      // Best-effort: keyword search still reaches the conversation.
    }
  }

  /// The embed surface, or null when no embed channel is activated (so the
  /// semantic pass stores text without vectors instead of firing a doomed call).
  EmbedSurface? _embedOrNull() {
    try {
      final chain = _providers.resolve(ProviderCapability.embed);
      return chain.isEmpty ? null : _providers.embedSurface();
    } catch (_) {
      return null;
    }
  }

  ConversationText _conversationText(Conversation c) => ConversationText(
    id: c.id,
    title: c.title ?? '',
    overview: (_structuredOverview(c)) ?? '',
    segments: [
      for (final s in c.transcript ?? const <TranscriptSegment>[])
        IndexedSegment(text: s.text, start: s.start, end: s.end, speaker: s.speaker),
    ],
  );

  static String? _structuredOverview(Conversation c) {
    final v = c.structured?['overview'];
    return v is String && v.trim().isNotEmpty ? v : null;
  }

  /// Auto-labels unnamed speakers by voiceprint after a conversation's speakers
  /// are known: a confident voice match is stamped `auto` (the app shows its
  /// "Likely" badge), and every cluster's print is cached for the person page's
  /// earlier-matches list. The owner's voiceprint is never written here — the
  /// owner voiceprint stays app-side and is never mixed in.
  Future<void> _autoLabelSpeakers(String conversationId) async {
    final surface = _providers.localVoiceprint;
    final audio = _conversations.conversationAudio(conversationId);
    if (surface == null || audio == null) return;
    try {
      final segments = _conversations.segments(conversationId);
      final bySpeaker = <String, List<TranscriptSegment>>{};
      // The owner rule reuses the confident-match threshold the person
      // classifier already uses (VoiceprintStore.matchThreshold, 0.85), so the
      // owner is only claimed on a strong voice match, never a near one.
      final ownerMatchThreshold = VoiceprintStore.matchThreshold;
      for (final s in segments) {
        if (s.isUser) continue;
        (bySpeaker[s.speaker] ??= []).add(s);
      }
      final prints = _voiceprints.allVoiceprints();
      for (final entry in bySpeaker.entries) {
        final lines = entry.value;
        final vector = await _speakerPrint(surface, audio, lines);
        if (vector == null) continue;
        // D-B7d-1: the diarize/voiceprint pass runs after the upload reply, so a
        // conversation deleted while _speakerPrint was awaited would otherwise
        // get its cluster print re-written into a row that no longer exists
        // (the tablet's orphan at 09:06). Re-check the conversation right before
        // the write and skip if it is gone.
        if (_conversations.get(conversationId) == null) return;
        final start = lines.first.start;
        final end = lines.last.end;
        final talk = lines.fold<double>(0, (a, s) => a + (s.end - s.start));
        _voiceprints.saveClusterPrint(conversationId, entry.key, vector, start: start, end: end, talkSeconds: talk);
        // With a stored owner print, first check whether this capture's voice is
        // the owner before naming it a person (D-B7b-1). A cluster that matches
        // the owner is the owner and stops — it must not be merged into a person
        // or the owner's identity is lost. No owner print: nobody is the owner.
        final owner = _ownerVoiceprint;
        if (owner != null && owner.isNotEmpty && vector.length == owner.length) {
          var dot = 0.0;
          for (var i = 0; i < owner.length; i++) {
            dot += owner[i] * vector[i];
          }
          if (dot >= ownerMatchThreshold) {
            final ids = [
              for (final s in lines)
                if (s.id != null) s.id!,
            ];
            _conversations.applyAutoLabel(conversationId, ids, personId: '', isUser: true, source: 'auto');
            continue;
          }
        }
        final result = _voiceprints.classify(vector, prints);
        if (result.personId == null || result.tier == VoiceMatchTier.none) continue;
        final ids = [
          for (final s in lines)
            if (s.id != null) s.id!,
        ];
        _conversations.applyAutoLabel(
          conversationId,
          ids,
          personId: result.personId!,
          isUser: false,
          source: result.tier == VoiceMatchTier.match ? 'auto' : 'auto',
        );
      }
    } catch (_) {
      // Voiceprint matching is an enhancement; never block finalize.
    }
  }

  Future<List<double>?> _speakerPrint(
    VoiceprintSurface surface,
    ({Uint8List pcm, int sampleRate}) audio,
    List<TranscriptSegment> lines,
  ) async {
    final embeddings = <List<double>>[];
    for (final s in lines) {
      final start = ((s.start * audio.sampleRate * 2 / 2).round() * 2).clamp(0, audio.pcm.length);
      final end = ((s.end * audio.sampleRate * 2 / 2).round() * 2).clamp(start, audio.pcm.length);
      if (end <= start) continue;
      final slice = Uint8List.fromList(Uint8List.sublistView(audio.pcm, start, end));
      try {
        final v = await surface.embed(slice, sampleRate: audio.sampleRate);
        if (v != null && v.isNotEmpty) embeddings.add(v);
      } catch (_) {
        // skip a bad slice
      }
    }
    if (embeddings.isEmpty) return null;
    final dim = embeddings.first.length;
    if (embeddings.any((v) => v.length != dim)) return null;
    final out = List<double>.filled(dim, 0);
    for (final v in embeddings) {
      for (var i = 0; i < dim; i++) {
        out[i] += v[i];
      }
    }
    var norm = 0.0;
    for (var i = 0; i < dim; i++) {
      out[i] /= embeddings.length;
      norm += out[i] * out[i];
    }
    if (norm <= 0) return null;
    final inv = 1.0 / sqrt(norm);
    return [for (final x in out) x * inv];
  }

  /// `/v2/voice-message/transcribe-stream`: one-shot PTT stream; hand back the
  /// transcript as segment arrays after each bounded batch (no conversation).
  Future<Response> _transcribeStreamSocket(Request req) async {
    final q = req.url.queryParameters;
    final sampleRate = int.tryParse(q['sample_rate'] ?? '') ?? 16000;
    final handler = webSocketHandler((WebSocketChannel channel, _) {
      final pcm = BytesBuilder(copy: false);
      channel.stream.listen(
        (Object? frame) async {
          if (frame is! List<int>) return;
          pcm.add(frame);
          if (pcm.length >= sampleRate * 2 * 4) {
            final bytes = pcm.takeBytes();
            try {
              final result = await _liveStt.transcribePcm(bytes, sampleRate: sampleRate, language: q['language']);
              channel.sink.add(
                jsonEncode([
                  for (final s in result.segments)
                    {'text': s.text, 'start': s.start, 'end': s.end, 'speaker': 'SPEAKER_00'},
                ]),
              );
            } on SttException {
              // no worker: ignore this batch.
            }
          }
        },
        onDone: () async {
          await channel.sink.close();
        },
      );
    });
    return handler(req);
  }

  Future<Response> _dispatch(Request req) async {
    final path = req.url.path;
    final method = req.method;

    // ---- provider cards / routes ----
    if (path == 'v1/provider/catalog' && method == 'GET') {
      return _json({
        'channels': [
          for (final d in kProviderCatalog)
            if (d.id == 'local-tts' && _providers.localTts.containsKey('local-tts'))
              {...d.toJson(), 'label': '系统语音'}
            else
              d.toJson(),
        ],
      });
    }
    if (path == 'v1/provider/settings' && method == 'GET') {
      return _json(_providers.settings.toJson());
    }
    if (path == 'v1/provider/settings' && (method == 'PUT' || method == 'POST')) {
      final body = await _body(req);
      final next = ProviderSettings.fromJson(body);
      _providers.save(next);
      return _json(_providers.settings.toJson());
    }
    if (path == 'v1/provider/active' && method == 'GET') {
      final cap = req.url.queryParameters['capability'];
      final caps = cap != null
          ? [capabilityFromName(cap)].whereType<ProviderCapability>().toList()
          : ProviderCapability.values;
      return _json({for (final c in caps) c.name: _providers.activatedFor(c)});
    }
    if (path == 'v1/provider/key' && method == 'PUT') {
      final body = await _body(req);
      final id = body['id'] as String? ?? '';
      if (id.isEmpty) return _json({'detail': 'id required'}, status: 400);
      final key = body['key'] as String?;
      if (key == null) {
        return _json({'detail': 'key required'}, status: 400);
      }
      _providers.keys.setKey(id, key);
      final d = descriptorOf(id);
      bool? valid;
      if (d != null && _providers.probeKeys && d.validatesKey && key.trim().isNotEmpty && d.capabilities.isNotEmpty) {
        final account = _providers.settings.account(id);
        final base = account != null && account.baseUrl.trim().isNotEmpty ? account.baseUrl.trim() : d.defaultBase;
        final models = await fetchProviderModels(
          descriptor: d,
          base: base,
          key: key.trim(),
          capability: d.capabilities.first,
        );
        valid = models.isNotEmpty;
        _providers.keys.setValid(id, valid);
      }
      return _json({'status': 'ok', 'valid': valid, 'activated': _providers.keys.activated(id)});
    }
    // On-device model channels: the app reports a completed download (or asks
    // to drop the model) so the card activates only after the model exists.
    if (path == 'v1/provider/model' && (method == 'PUT' || method == 'POST')) {
      final body = await _body(req);
      final id = body['id'] as String? ?? '';
      if (id.isEmpty) return _json({'detail': 'id required'}, status: 400);
      final d = descriptorOf(id);
      if (d == null) return _json({'detail': 'unknown channel'}, status: 400);
      if (!d.requiresModel) {
        return _json({'detail': 'channel requires no on-device model'}, status: 400);
      }
      // Model is optional in the wire call: the catalog's static list is the
      // default selection (whisper 'tiny', sensevoice 'int8', llm
      // 'edge-llama-qwen3.5-0.8b-q4_k_m'). Every requiresModel card has
      // exactly one capability today; firstOrNull keeps that assumption
      // local.
      final model = (body['model'] as String?)?.isNotEmpty == true
          ? body['model'] as String
          : (d.staticModels.entries.firstOrNull?.value.firstOrNull ?? '');
      final size = (body['sizeBytes'] as num?)?.toInt() ?? 0;
      _providers.keys.setModelState(id, model: model, sizeBytes: size);
      return _json({
        'status': 'ok',
        'activated': _providers.keys.activated(id),
        'model_state': _providers.keys.modelState(id),
      });
    }
    if (path == 'v1/provider/model' && method == 'DELETE') {
      final body = await _body(req);
      final id = body['id'] as String? ?? '';
      if (id.isEmpty) return _json({'detail': 'id required'}, status: 400);
      final d = descriptorOf(id);
      if (d == null) return _json({'detail': 'unknown channel'}, status: 400);
      if (!d.requiresModel) {
        return _json({'detail': 'channel requires no on-device model'}, status: 400);
      }
      _providers.keys.clearModelState(id);
      return _json({'status': 'ok', 'activated': _providers.keys.activated(id)});
    }
    if (path == 'v1/provider/discover' && method == 'POST') {
      final body = await _body(req);
      final id = body['id'] as String? ?? '';
      final capName = body['capability'] as String? ?? '';
      final cap = capabilityFromName(capName);
      final account = _providers.settings.account(id);
      final d = descriptorOf(id);
      if (account == null || d == null || cap == null) {
        return _json({'detail': 'unknown channel/capability'}, status: 400);
      }
      final base = account.baseUrl.trim().isNotEmpty ? account.baseUrl.trim() : d.defaultBase;
      final key = _providers.keys.key(id);
      final urls = modelUrlCandidates(base, d);
      final models = key == null
          ? const <String>[]
          : await fetchProviderModels(descriptor: d, base: base, key: key, capability: cap);
      return _json({
        'id': id,
        'capability': cap.name,
        'candidates': models.isEmpty ? account.candidates(cap) : models,
        'models': models,
        'valid': models.isNotEmpty,
        'discoverable': urls.isNotEmpty,
        'urls': urls,
      });
    }

    // ---- card switches ----
    // Booleans the card page toggles that are neither routes nor keys.
    if (path == 'v1/provider/flags' && method == 'GET') {
      return _json(_providers.flags());
    }
    if (path == 'v1/provider/flags' && (method == 'PUT' || method == 'POST')) {
      final body = await _body(req);
      final denoise = body['audio_denoise'];
      if (denoise is bool) _providers.setAudioDenoise(denoise);
      return _json(_providers.flags());
    }

    // ---- retained audio window ----
    // One setting decides how long kept capture stays (owner decision 2026-12-08):
    // 7 days by default, 1–30 accepted, anything else clamped to the nearest bound.
    if (path == 'v1/users/audio-retention' && method == 'GET') {
      return _json({'days': _conversations.audioRetentionDays});
    }
    if (path == 'v1/users/audio-retention' && (method == 'PUT' || method == 'POST')) {
      final body = await _body(req);
      final days = body['days'];
      if (days is num) {
        _conversations.setAudioRetentionDays(days.toInt());
        _conversations.sweepConversationAudioNow();
      }
      return _json({'days': _conversations.audioRetentionDays});
    }

    // ---- health ----
    if (path == 'health' || path == 'ready') {
      return _json({'status': 'ok', 'stage': 'offline', 'uid': kLocalUserId});
    }
    if (path == 'v1/health') return _json({'status': 'ok'});
    if (path == 'metrics') {
      return Response.ok('# flutter_backend\n', headers: {'content-type': 'text/plain; version=0.0.4'});
    }
    if (path == '_internal/boot') {
      return _json({'booted': _db.getSetting('booted'), 'uid': kLocalUserId});
    }

    // ---- stt ----
    if (path == 'v2/voice-message/transcribe' && method == 'POST') {
      return _transcribe(req);
    }
    if (path == 'v1/stt/transcribe' && method == 'POST') {
      return _transcribe(req);
    }

    // ---- tts ----
    if (path == 'v1/tts/voices' && method == 'GET') {
      // Local piper keeps its catalog; any other routed TTS channel advertises
      // just its configured voice (no cross-provider voice enum exists here).
      final chain = _providers.resolve(ProviderCapability.tts);
      final primary = chain.isEmpty ? null : chain.first;
      if (primary == null || primary.id == 'local-tts') {
        return _json({'voices': kTtsVoices, 'default_voice_id': _userVoice()});
      }
      final voice = primary.voice.isEmpty ? _userVoice() : primary.voice;
      return _json({
        'voices': [
          {'id': voice, 'name': voice},
        ],
        'default_voice_id': voice,
      });
    }
    if (path == 'v1/users/voice') {
      if (method == 'GET') {
        return _json({'voice_id': _userVoice()});
      }
      if (method == 'PATCH') {
        final body = await _body(req);
        final vid = body['voice_id'] as String?;
        if (vid != null) _db.setSetting('assistant_voice', vid);
        return _json({'voice_id': _userVoice()});
      }
    }
    if ((path == 'v2/tts/synthesize' || path == 'v1/tts/synthesize') && method == 'POST') {
      final reqBody = await _body(req);
      final text = (reqBody['text'] as String? ?? '').trim();
      if (text.isEmpty) {
        return _json({'detail': 'text must not be empty'}, status: 400);
      }
      if (text.length > 5000) {
        return _json({'detail': 'text exceeds maximum length of 5000 characters'}, status: 400);
      }
      final voiceId = reqBody['voice_id'] as String? ?? _userVoice();
      try {
        final audio = await _tts.synthesize(TtsRequest(text, voiceId: voiceId));
        // Workers return MP3; an on-device surface returns the system
        // engine's RIFF/WAV. Tag by header so clients pick the right decoder.
        final isWav =
            audio.length >= 12 &&
            String.fromCharCodes(audio.take(4)) == 'RIFF' &&
            String.fromCharCodes(audio.skip(8).take(4)) == 'WAVE';
        return Response.ok(audio, headers: {'content-type': isWav ? 'audio/wav' : 'audio/mpeg'});
      } on TtsException catch (e) {
        return _json({'detail': 'tts unavailable: ${e.message}'}, status: 503);
      }
    }

    // ---- users / profile ----
    if (path == 'v1/users/profile' && method == 'GET') {
      return _json(_users.profile());
    }
    if ((path == 'v1/users/me' || path == 'v1/users/me/profile') && method == 'GET') {
      return _json(_users.profile());
    }
    if (path == 'v1/users/ai-profile') {
      if (method == 'GET') return _json(_users.aiProfile());
      if (method == 'PATCH') {
        return _json(_users.setAiProfile(await _body(req)));
      }
      if (method == 'POST') {
        return _json(_users.setAiProfile(await _body(req)));
      }
      if (method == 'DELETE') {
        _users.deleteAiProfile();
        return Response(204);
      }
    }
    if (path == 'v1/users/ai-profile/refresh' && method == 'POST') {
      return _json(_users.setAiProfile({'profile_text': '基于本地对话自动生成'}));
    }
    if (path == 'v1/users/language') {
      if (method == 'GET') return _json({'language': _db.getSetting('language') ?? 'zh'});
      if (method == 'PATCH') {
        final body = await _body(req);
        final language = body['language'] as String? ?? 'zh';
        _db.setSetting('language', language);
        return _json({'language': language, 'status': 'ok', 'single_language_mode': false});
      }
    }
    if (path == 'v1/users/people') {
      if (method == 'GET') return _json(_peopleWire(req.requestedUri));
      if (method == 'POST') {
        final body = await _body(req);
        final id = _uuid.v4();
        _users.upsertPerson(id, body['name'] as String? ?? '');
        return _json(_personWire(id, req.requestedUri));
      }
    }
    final personId = _match(path, 'v1/users/people/');
    if (personId != null && !personId.contains('/') && method == 'GET') {
      final p = _personWire(personId, req.requestedUri);
      return p == null ? _json({'detail': 'Person not found'}, status: 404) : _json(p);
    }
    if (personId != null && !personId.contains('/') && method == 'DELETE') {
      _users.deletePerson(personId);
      _conversations.clearPerson(personId);
      _voiceprints.deleteVoiceprint(personId);
      _voiceprints.deleteAllSpeechSamples(personId);
      return Response(204);
    }
    if (path == 'v1/users/daily-summaries') {
      if (method == 'GET') {
        final q = req.url.queryParameters;
        // First recap-list fetch of the day generates yesterday's recap once
        // (the app's Home opens once per day; existing ones are not rebuilt).
        await _users.ensureYesterdayRecap();
        return _json({
          'summaries': _users.listDailySummaries(
            limit: int.tryParse(q['limit'] ?? '') ?? 30,
            offset: int.tryParse(q['offset'] ?? '') ?? 0,
          ),
        });
      }
      if (method == 'POST') {
        final body = await _body(req);
        final date = body['date'] as String? ?? '${DateTime.now()}'.substring(0, 10);
        final summary = await _users.buildDailySummary(date);
        _users.upsertDailySummary(summary);
        return _json(summary);
      }
    }
    if (path.startsWith('v1/users/daily-summaries/') && method == 'GET') {
      final key = path.substring('v1/users/daily-summaries/'.length);
      // A date names the build-on-demand path (stored first if present); any
      // other id is a stored summary the list page produced ("summary-YYYY-MM-DD").
      Map<String, dynamic>? summary;
      if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(key)) {
        summary = _users.storedDailySummary(key) ?? await _users.buildDailySummary(key);
      } else {
        final rows = _db.db.select('SELECT content FROM daily_summaries WHERE id = ?', [key]);
        summary = rows.isEmpty ? null : jsonDecode(rows.first['content'] as String) as Map<String, dynamic>;
      }
      if (summary == null) return _json({'detail': 'Not Found'}, status: 404);
      return _json(summary);
    }
    if (path == 'v1/flags' && method == 'GET') {
      return _json(_users.flags());
    }

    // ---- goals ----
    if (path == 'v1/goals' && method == 'GET') {
      return _json(_users.currentGoal());
    }
    if (path == 'v1/goals/all' && method == 'GET') {
      return _json(_users.listGoals());
    }
    if (path == 'v1/goals' && method == 'POST') {
      final body = await _body(req);
      final id = _uuid.v4();
      _users.upsertGoal({
        'id': id,
        'title': body['title'] ?? '',
        'desired_outcome': body['desired_outcome'] ?? '',
        'status': 'active',
      });
      return _json(_users.getGoal(id));
    }
    final goalId = _match(path, 'v1/goals/');
    if (goalId != null && !goalId.contains('/')) {
      final g = _users.getGoal(goalId);
      if (method == 'GET') {
        return g == null ? _json({'detail': 'Not Found'}, status: 404) : _json(g);
      }
      if (method == 'PATCH' || method == 'DELETE') {
        if (g == null) return _json({'detail': 'Not Found'}, status: 404);
        if (method == 'DELETE') {
          _users.deleteGoal(goalId);
          return Response(204);
        }
        final body = await _body(req);
        _users.upsertGoal({
          'id': goalId,
          'title': body['title'] ?? g['title'],
          'desired_outcome': body['desired_outcome'] ?? g['desired_outcome'],
          'status': body['status'] ?? g['status'],
          'created_at': g['created_at'],
        });
        return _json(_users.getGoal(goalId));
      }
    }

    // ---- folders ----
    if (path == 'v1/folders') {
      if (method == 'GET') return _json(_users.listFolders());
      if (method == 'POST') {
        final body = await _body(req);
        final id = _uuid.v4();
        _users.upsertFolder({
          'id': id,
          'name': body['name'] ?? '未命名文件夹',
          'color': body['color'],
          'description': body['description'],
          'icon': body['icon'],
        });
        return _json(_users.getFolder(id));
      }
    }
    final folderId = _match(path, 'v1/folders/');
    if (folderId != null && !folderId.contains('/')) {
      final f = _users.getFolder(folderId);
      if (method == 'PATCH') {
        if (f == null) return _json({'detail': 'Not Found'}, status: 404);
        final body = await _body(req);
        _users.upsertFolder({
          'id': folderId,
          'name': body['name'] ?? f['name'],
          'color': body['color'] ?? f['color'],
          'description': body['description'] ?? f['description'],
          'icon': body['icon'] ?? f['icon'],
          'created_at': f['created_at'],
        });
        return _json(_users.getFolder(folderId));
      }
      if (method == 'DELETE') {
        _users.deleteFolder(folderId);
        return Response(204);
      }
      if (method == 'GET' && f != null) return _json(f);
    }

    // ---- sync: capture manifest / end ----
    if (path == 'v2/sync-capture-manifest' && method == 'POST') {
      final body = await _body(req);
      final convId = body['conversation_id'] as String? ?? _uuid.v4();
      final files = (body['files'] as List?) ?? const [];
      // The claimed file names ride along so a later upload without an
      // explicit conversation_id can join this manifest's conversation.
      final names = [
        for (final f in files)
          if (f is Map && f['name'] is String) f['name'] as String,
      ];
      final manifest = {
        'version': 1,
        'conversation_id': convId,
        'accepted_files': files.length,
        'files': names,
        'blobs': <Object>[],
      };
      _db.db.execute(
        'INSERT INTO sync_ledger (id, kind, created_at, payload) VALUES (?, ?, ?, ?) '
        'ON CONFLICT(id) DO UPDATE SET payload=excluded.payload',
        [convId, 'manifest', DateTime.now().toIso8601String(), jsonEncode(manifest)],
      );
      return _json({'manifest': jsonEncode(manifest)});
    }
    if (path == 'v2/sync-capture-end' && method == 'POST') {
      final body = await _body(req);
      _db.db.execute(
        'INSERT INTO sync_ledger (id, kind, created_at, payload) VALUES (?, ?, ?, ?) '
        'ON CONFLICT(id) DO UPDATE SET payload=excluded.payload',
        ['end-${_uuid.v4()}', 'capture_end', DateTime.now().toIso8601String(), jsonEncode(body)],
      );
      return _json({'accepted': true, 'retry': false});
    }
    if (path == 'v2/sync-local-files' && method == 'POST') {
      return _syncLocalFilesUpload(req);
    }
    if (path.startsWith('v2/sync-local-files/') && method == 'GET') {
      final jobId = path.substring('v2/sync-local-files/'.length);
      final rows = _db.db.select('SELECT payload FROM sync_ledger WHERE id = ? AND kind = ?', [jobId, 'sync_job']);
      if (rows.isEmpty) return _json({'detail': 'Not Found'}, status: 404);
      return _json(jsonDecode(rows.first['payload'] as String));
    }

    // ---- desktop messages (durable chat persistence, separate from v2/messages) ----
    if (path == 'v2/desktop/messages') {
      final q = req.url.queryParameters;
      if (method == 'GET') {
        return _json(_chat.messages(chatSessionId: q['chat_session_id'], limit: 100).map((m) => m.toWire()).toList());
      }
      if (method == 'POST') {
        final body = await _body(req);
        final text = (body['text'] as String? ?? '').trim();
        if (text.isEmpty) {
          return _json({'detail': 'text must not be empty'}, status: 400);
        }
        final m = ChatMessage(
          id: _uuid.v4(),
          role: body['sender'] as String? ?? 'user',
          text: text,
          createdAt: DateTime.now(),
          chatSessionId: body['chat_session_id'] as String?,
        );
        _chat.insertMessage(m);
        return _json(m.toWire());
      }
      if (method == 'DELETE') {
        _chat.clearMessages(chatSessionId: q['chat_session_id']);
        return Response(204);
      }
    }

    // ---- misc desktop: prompts, subscription, model pick, updates feed ----
    if (path == 'v2/desktop/prompts' && method == 'GET') {
      return _json({'version': 'local', 'prompts': <Object>[]});
    }
    if (path == 'v1/users/me/subscription' && method == 'GET') {
      return _json({'plan': 'local', 'status': 'active', 'is_paid': false, 'features': <Object>[]});
    }
    if (path == 'v1/users/me/usage-quota' && method == 'GET') {
      return _json({'used': 0, 'limit': null, 'unlimited': true});
    }
    if (path == 'v1/users/me/trial' && method == 'GET') {
      return _json({'eligible': false, 'active': false});
    }
    if (path == 'v1/auto/model-pick' && method == 'GET') {
      // Report the routed LLM channel so desktop/mobile agree with what the
      // backend will actually call.
      final chain = _providers.resolve(ProviderCapability.llm);
      final primary = chain.isEmpty ? null : chain.first;
      return _json({
        'provider': primary?.id ?? 'local',
        'model': (primary == null || primary.model.isEmpty) ? 'deepseek-flash' : primary.model,
      });
    }
    if (path.startsWith('v2/desktop/update-feed') && method == 'GET') {
      return _json({'feed_url': '', 'channel': 'local', 'version': 'local'});
    }
    if (path == 'v1/users/fcm-token' && method == 'POST') {
      return _json({'status': 'ok'});
    }
    if (path == 'v1/users/time-zone' && method == 'PUT') {
      return _json({'status': 'ok'});
    }

    // ---- desktop glue / realtime ----
    if (path == 'v2/realtime/session' && method == 'POST') {
      // Ephemeral realtime token mint: a local build has no hanging realtime
      // provider. Return an inert session the client treats as usable-soon;
      // the desktop voice hub degrades when its provider is unreachable.
      return _json({
        'session_id': 'realtime-${_uuid.v4()}',
        'provider': req.url.queryParameters['provider'] ?? 'local',
        'client_secret': {'value': _uuid.v4().replaceAll('-', '')},
        'expires_at': DateTime.now().add(const Duration(minutes: 10)).toIso8601String(),
      });
    }
    if (path == 'v3/speech-profile/stt-availability' && method == 'GET') {
      return _json({'available': true, 'provider': 'local'});
    }
    if (path.startsWith('v1/proxy/gemini')) {
      // Desktop Gemini proxy: route generateContent to the local LLM;
      // embedContent goes through the on-device embedding surface when the
      // local-embed card is active (otherwise the zero-vector stub keeps
      // shape-compatible replies flowing).
      if (method == 'POST') {
        final body = await _body(req);
        if (path.contains('embed')) {
          final texts = _embedRequestTexts(body);
          final surface = _providers.embedSurface();
          if (texts.isNotEmpty) {
            try {
              final vectors = await surface.embed(texts);
              return _json(_embedReplyVectors(vectors));
            } catch (_) {
              // fall through to the stub below.
            }
          }
          return _json(_embedReply(body));
        }
        final messages = _geminiMessages(body);
        try {
          final reply = await _llm.complete(messages);
          return _json(_geminiContentReply(reply.content));
        } on LlmException catch (e) {
          return _json({
            'error': {'message': e.message},
          }, status: 502);
        }
      }
    }

    // ---- search overview ----
    if (path == 'v1/search/overview' && method == 'GET') {
      return _json({
        'memories': _knowledge.listMemories().length,
        'people': _users.listPeople().length,
        'folders': _users.listFolders(),
        'places': 0,
        'recaps': 0,
        'starred': 0,
      });
    }

    // ---- apps / personas ----
    if (path == 'v1/apps/mcp' && method == 'POST') {
      // Register an external MCP server as an app. Owned by ExtraRoutes (it
      // holds the MCP client); this branch is here because `v1/apps/{id}`
      // would otherwise swallow `mcp` as an app id.
      return _extra.registerMcp(req, () => _body(req));
    }
    if (path == 'v2/apps' && method == 'GET') {
      return _json({'data': _apps(), 'count': _apps().length, 'has_more': false, 'offset': 0, 'limit': 0});
    }
    if ((path == 'v1/apps/enable' || path == 'v1/apps/disable') && method == 'POST') {
      final appId = req.url.queryParameters['app_id'];
      if (appId != null && appId.isNotEmpty) {
        _conversations.setAppEnabled(appId, path == 'v1/apps/enable');
      }
      return _json({'status': 'ok', 'app_id': appId});
    }
    if ((path == 'v1/apps' || path == 'v1/apps/enabled') && method == 'GET') {
      if (path == 'v1/apps/enabled') {
        return _json(_apps().map((a) => a['id']).toList());
      }
      return _json(_apps());
    }
    if (path == 'v1/personas' && method == 'GET') {
      return _json(_apps().firstWhere((a) => a['category'] == 'persona', orElse: () => <String, dynamic>{}));
    }
    final appId = _match(path, 'v1/apps/');
    if (appId != null && !appId.contains('/')) {
      if (method == 'GET') {
        final app = _apps().where((a) => a['id'] == appId).firstOrNull;
        return app == null ? _json({'detail': 'Not Found'}, status: 404) : _json(app);
      }
      if (method == 'POST') {
        // enable/disable use query (not body); reviews post under {id}/review.
        return _json({'status': 'ok'});
      }
      if (method == 'DELETE' && _conversations.isRegisteredApp(appId)) {
        _conversations.deleteRegisteredApp(appId);
        return _json({'status': 'ok'});
      }
    }
    if (path.startsWith('v1/apps/unapproved') && method == 'GET') {
      return _json(<Object>[]);
    }

    // ---- memories extract ----
    if (path == 'v1/memories/extract' && method == 'POST') {
      final body = await _body(req);
      final text = (body['text'] as String? ?? '').trim();
      if (text.isEmpty) {
        return _json({'detail': 'text must not be empty'}, status: 400);
      }
      try {
        final reply = await _llm.complete([
          {'role': 'system', 'content': _memoryExtractPrompt},
          {'role': 'user', 'content': text},
        ], temperature: 0.1);
        final facts = _memoryFromReply(reply.content);
        final created = <Map<String, dynamic>>[];
        for (final f in facts) {
          final m = Memory(id: _uuid.v4(), content: f, createdAt: DateTime.now());
          _knowledge.upsertMemory(m);
          created.add(m.toWire());
        }
        return _json({'memories': created});
      } on LlmException catch (e) {
        return _json({'detail': e.message}, status: 502);
      }
    }

    // ---- home feed ----
    if (path == 'v1/home/feed' && method == 'GET') {
      final limit = int.tryParse(req.url.queryParameters['limit'] ?? '') ?? 20;
      final items = _knowledge.listMemories(limit: limit).map((m) => {'kind': 'memory', 'content': m.content}).toList();
      return _json({'generation': 'local', 'items': items, 'has_more': false, 'next_cursor': '', 'truncated': false});
    }

    // ---- memories ----
    if (path == 'v3/memories') {
      final q = req.url.queryParameters;
      if (method == 'GET') {
        final list = _knowledge.listMemories(
          limit: int.tryParse(q['limit'] ?? '') ?? 50,
          offset: int.tryParse(q['offset'] ?? '') ?? 0,
        );
        return _json(list.map((m) => m.toWire()).toList());
      }
      if (method == 'POST') {
        final body = await _body(req);
        final m = Memory(
          id: _uuid.v4(),
          content: (body['content'] as String? ?? '').trim(),
          category: body['category'] as String? ?? 'interesting',
          createdAt: DateTime.now(),
        );
        if (m.content.isEmpty) {
          return _json({'detail': 'content must not be empty'}, status: 400);
        }
        _knowledge.upsertMemory(await _withEmbedding(m));
        return _json(m.toWire());
      }
      if (method == 'DELETE') {
        _knowledge.clearMemories();
        return _json({'status': 'ok'});
      }
    }
    if (path == 'v3/memories/batch' && method == 'POST') {
      final body = await _body(req);
      final items = (body['memories'] as List? ?? body as List? ?? const []);
      var n = 0;
      for (final raw in items) {
        final map = raw as Map;
        final content = (map['content'] as String? ?? '').trim();
        if (content.isEmpty) continue;
        _knowledge.upsertMemory(
          await _withEmbedding(Memory(id: _uuid.v4(), content: content, createdAt: DateTime.now())),
        );
        n++;
      }
      return _json({'created': n});
    }
    final memId = _match(path, 'v3/memories/');
    if (memId != null && !memId.contains('/')) {
      if (method == 'PATCH') {
        final body = await _body(req);
        final existing = _knowledge.getMemory(memId);
        if (existing == null) return _json({'detail': 'Not Found'}, status: 404);
        final m = Memory(
          id: existing.id,
          content: body['content'] as String? ?? existing.content,
          category: body['category'] as String? ?? existing.category,
          createdAt: existing.createdAt,
          sourceConversationId: existing.sourceConversationId,
        );
        _knowledge.upsertMemory(await _withEmbedding(m));
        return _json(m.toWire());
      }
      if (method == 'DELETE') {
        _knowledge.deleteMemory(memId);
        return _json({'status': 'ok'});
      }
    }
    if (path == 'memory/search' && method == 'GET') {
      final query = req.url.queryParameters['query'] ?? '';
      final limit = int.tryParse(req.url.queryParameters['limit'] ?? '') ?? 10;
      if (query.isEmpty) return _json({'items': <Object>[]});
      // Prefer semantic search when the embed engine is present.
      final hits = await _searchMemoriesSmart(query, limit: limit);
      return _json({'items': hits.map((m) => m.toWire()).toList(), 'query': query});
    }
    if (path == 'memory/vector/search' && method == 'POST') {
      final body = await _body(req);
      final query = (body['query'] as String? ?? '').trim();
      if (query.isEmpty) return _json({'items': <Object>[]});
      final hits = await _searchMemoriesSmart(query, limit: int.tryParse('${body['limit'] ?? 10}') ?? 10);
      return _json({'items': hits.map((m) => m.toWire()).toList()});
    }

    // ---- action items ----
    if (path == 'v1/action-items') {
      final q = req.url.queryParameters;
      if (method == 'GET') {
        final list = _knowledge.listActionItems(
          limit: int.tryParse(q['limit'] ?? '') ?? 50,
          offset: int.tryParse(q['offset'] ?? '') ?? 0,
        );
        return _json({'action_items': list.map((a) => a.toWire()).toList(), 'has_more': false, 'truncated': false});
      }
      if (method == 'POST') {
        final body = await _body(req);
        final desc = (body['description'] as String? ?? body['text'] as String? ?? '').trim();
        if (desc.isEmpty) {
          return _json({'detail': 'description must not be empty'}, status: 400);
        }
        final a = ActionItem(
          id: _uuid.v4(),
          description: desc,
          createdAt: DateTime.now(),
          conversationId: body['conversation_id'] as String?,
          source: body['source'] as String?,
        );
        _knowledge.upsertActionItem(a);
        return _json(a.toWire());
      }
    }
    final aiId = _match(path, 'v1/action-items/');
    if (aiId != null && !aiId.contains('/')) {
      final existing = _knowledge.getActionItem(aiId);
      if (method == 'GET') {
        return existing == null ? _json({'detail': 'Not Found'}, status: 404) : _json(existing.toWire());
      }
      if (method == 'PATCH') {
        if (existing == null) return _json({'detail': 'Not Found'}, status: 404);
        final body = await _body(req);
        final a = ActionItem(
          id: existing.id,
          description: body['description'] as String? ?? existing.description,
          completed: body['completed'] as bool? ?? existing.completed,
          createdAt: existing.createdAt,
          completedAt: (body['completed'] as bool? ?? existing.completed)
              ? (existing.completedAt ?? DateTime.now())
              : null,
          conversationId: existing.conversationId,
          dueAt: existing.dueAt,
        );
        _knowledge.upsertActionItem(a);
        return _json(a.toWire());
      }
      if (method == 'DELETE') {
        _knowledge.deleteActionItem(aiId);
        return Response(204);
      }
    }

    // ---- chat: desktop completions ----
    if (path == 'v2/chat/completions' && method == 'POST') {
      final body = await _body(req);
      // OpenAI tool calling runs as a prompt-level protocol: LlmSurface has
      // no tools parameter, so the tools become a leading system message and
      // the reply text is parsed back into OpenAI tool_calls.
      final tools = (body['tools'] as List?) ?? const [];
      final temperature = (body['temperature'] as num?)?.toDouble();
      final messages = ((body['messages'] as List?) ?? const []).map((e) => _roleContent(e as Map)).toList();
      if (tools.isNotEmpty) {
        messages.insert(0, {'role': 'system', 'content': toolsProtocolPrompt(tools, toolChoice: body['tool_choice'])});
      }
      final stream = body['stream'] == true;
      try {
        if (stream) {
          final chunks = _llm.stream(messages, model: body['model'] as String?, temperature: temperature);
          return Response.ok(
            _chatCompletionsStream(chunks, tools: tools, model: (body['model'] as String?) ?? 'deepseek-flash'),
            headers: {'content-type': 'text/event-stream; charset=utf-8'},
            // Same unbuffered-output requirement as /v2/messages above.
            context: {'shelf.io.buffer_output': false},
          );
        }
        final reply = await _llm.complete(messages, model: body['model'] as String?, temperature: temperature);
        final toolCalls = tools.isEmpty ? null : parseToolCalls(reply.content);
        return _json(
          chatCompletionResponse(
            model: reply.model ?? (body['model'] as String?) ?? 'deepseek-flash',
            content: toolCalls == null ? reply.content : null,
            toolCalls: toolCalls,
            finishReason: toolCalls == null ? 'stop' : 'tool_calls',
          ),
        );
      } on LlmException catch (e) {
        return _json({
          'error': {'message': e.message},
        }, status: 502);
      }
    }

    // ---- chat: client-executed device tool results ----
    // Claims /v2/messages/device-tool/{call_id}/result before the v2/messages
    // exact match can 404 it into the extra-rates long tail.
    final toolResultTail = _match(path, 'v2/messages/device-tool/');
    if (toolResultTail != null && method == 'POST' && toolResultTail.endsWith('/result')) {
      final callId = toolResultTail.substring(0, toolResultTail.length - '/result'.length);
      final raw = await req.readAsString();
      final localBody = raw.isEmpty ? <String, dynamic>{} : jsonDecode(raw);
      final body = localBody is Map ? localBody.cast<String, dynamic>() : <String, dynamic>{};
      final result = body['result'];
      final payload = result is Map ? Map<String, dynamic>.from(result) : {'ok': false, 'reason': 'invalid_result'};
      final capped = _capScreenSnapshot(payload);
      final waitedMs = _pendingTools.ageMs(callId, DateTime.now());
      final waiter = _pendingTools.complete(callId, payload);
      // D-B14-3: the result POST is the only thing that hands the turn's
      // completer; log it so a「结果到了却没交给等着那一轮」is one visible
      // logcat line. `delivered` when a waiter existed, `late` when the entry
      // was already consumed or timed out. No result content, no key.
      print(
        '[device-tool] ${waiter ? 'delivered' : 'late'} call_id=$callId '
        'waited_ms=${waitedMs ?? '-'} raw_bytes=${utf8.encode(raw).length} '
        'capped_bytes=${utf8.encode(jsonEncode(capped)).length}',
      );
      return _json({'status': 'ok'});
    }

    // ---- chat: mobile v2/messages (SSE) ----
    if (path == 'v2/messages') {
      final q = req.url.queryParameters;
      if (method == 'GET') {
        final list = _chat.messages(
          chatSessionId: q['chat_session_id'],
          limit: int.tryParse(q['limit'] ?? '') ?? 50,
          offset: int.tryParse(q['offset'] ?? '') ?? 0,
        );
        return _json(list.map((m) => m.toWire()).toList());
      }
      if (method == 'DELETE') {
        _chat.clearMessages(chatSessionId: q['chat_session_id']);
        return Response(204);
      }
      if (method == 'POST') {
        return _sendChatMessage(req);
      }
    }

    // ---- chat sessions ----
    if (path == 'v2/chat-sessions') {
      final q = req.url.queryParameters;
      if (method == 'GET') {
        final list = _chat.listSessions(
          limit: int.tryParse(q['limit'] ?? '') ?? 50,
          offset: int.tryParse(q['offset'] ?? '') ?? 0,
        );
        return _json(list.map((s) => s.toWire()).toList());
      }
      if (method == 'POST') {
        final body = await _body(req);
        final s = ChatSession(
          id: _uuid.v4(),
          createdAt: DateTime.now(),
          title: body['title'] as String?,
          appId: body['app_id'] as String?,
        );
        _chat.upsertSession(s);
        return _json(s.toWire());
      }
    }
    final sessId = _match(path, 'v2/chat-sessions/');
    if (sessId != null && !sessId.contains('/')) {
      if (method == 'GET') {
        final s = _chat.getSession(sessId);
        return s == null ? _json({'detail': 'Not Found'}, status: 404) : _json(s.toWire());
      }
      if (method == 'PATCH') {
        final body = await _body(req);
        final s = _chat.getSession(sessId);
        if (s == null) return _json({'detail': 'Not Found'}, status: 404);
        final updated = ChatSession(
          id: s.id,
          createdAt: s.createdAt,
          title: body['title'] as String? ?? s.title,
          appId: s.appId,
          starred: body['starred'] as bool? ?? s.starred,
          preview: s.preview,
        );
        _chat.upsertSession(updated);
        return _json(updated.toWire());
      }
      if (method == 'DELETE') {
        _chat.deleteSession(sessId);
        return Response(204);
      }
    }

    // ---- conversations ----
    if (path == 'v1/conversations' && method == 'GET') {
      final q = req.url.queryParameters;
      final limit = int.tryParse(q['limit'] ?? '') ?? 50;
      final offset = int.tryParse(q['offset'] ?? '') ?? 0;
      final list = _conversations.list(limit: limit, offset: offset);
      return _json(list.map((c) => c.toJson()).toList());
    }
    if (path == 'v1/conversations' && method == 'POST') {
      // Upstream: process the in-progress conversation. Locally that is the
      // kept-audio row group plus the live-streamed segments under the WS
      // client id — mint that row, diarize, and run the pipeline. Nothing
      // kept stays 404, which the app treats as the benign "already
      // finalized" race.
      final id = _conversations.latestKeptAudioConversationId();
      if (id == null) return _json({'detail': 'Not Found'}, status: 404);
      if (_conversations.get(id) == null) _conversations.mintKeptConversation(id);
      await _applyDiarization(id);
      await _autoLabelSpeakers(id);
      final result = await _pipeline.process(id);
      await _indexConversation(id);
      return _json({
        'messages': <Object>[],
        'conversation': {
          ..._conversations.toWire(id),
          'pipeline': {'processed': result.processed, 'memories': result.memories, 'action_items': result.actionItems},
        },
      });
    }
    if (path == 'v1/conversations/count' && method == 'GET') {
      return _json({'count': _conversations.count()});
    }
    if (path == 'v1/conversations/from-segments' && method == 'POST') {
      // Desktop / on-device path: segments arrive ready-made and no capture
      // audio was kept, so speaker diarization does not apply here (the
      // transcript keeps whatever speakers the client sent).
      final body = await _body(req);
      final segs = (body['transcript_segments'] as List? ?? body['segments'] as List? ?? [])
          .map((e) => TranscriptSegment.fromJson(e as Map<String, dynamic>))
          .toList();
      final now = DateTime.now();
      // A client_session_id makes the upload idempotent/continuable: chunks
      // append to the same conversation instead of minting one per chunk.
      final bodyId = body['client_session_id'] as String?;
      final startedAt = body['started_at'] is String ? DateTime.parse(body['started_at'] as String) : now;
      final finishedAt = body['finished_at'] is String ? DateTime.parse(body['finished_at'] as String) : now;
      final id = bodyId != null && bodyId.isNotEmpty ? bodyId : _uuid.v4();
      // The phone-mic on-device lane sends the recording's place in the body
      // (the cloud lane sends it in the `X-Omi-Conversation-Geolocation`
      // header); either way it is stored with the conversation and never sent
      // anywhere else.
      final geolocation = body['geolocation'] is Map ? Map<String, dynamic>.from(body['geolocation'] as Map) : null;
      // D-B7-6: the on-device lane joins a nearby conversation on *capture* time
      // too. Only when the client sent a real recording start do we merge
      // (processing-time uploads — no `started_at` — keep minting one row, so
      // unrelated uploads never fuse just because they arrived together). When
      // the capture start falls within ±120 s of an existing conversation the
      // segments append to it, keeping a long recording the phone split across
      // several WAL groups as one conversation.
      final candidate = body['started_at'] is String
          ? selectMergeTarget(_conversations.mergeCandidates(startedAt, finishedAt), start: startedAt, end: finishedAt)
          : null;
      final targetId = candidate == null || candidate.id == id ? id : candidate.id;
      // D-B7d-2: segments are deduped by their WAL files' identity. The phone
      // ondevice runner can re-hand the same WAL to this lane (a from-segments
      // retry, or a re-drain after the earlier conversation was deleted), and
      // the old path appended its lines a second time — the B7d A+B+C capture
      // showed "今天我把停在楼下那辆自行车…" twice at two offsets. A file already
      // merged into a conversation is skipped; only files not yet seen append
      // their segments (and their audio reference).
      final audioPaths = (body['audio_paths'] as List? ?? const [])
          .whereType<String>()
          .where((p) => p.isNotEmpty)
          .toList();
      final newWalPaths = <String>[
        for (final p in audioPaths)
          if (!_walFileAlreadyMerged(p, targetId)) p,
      ];
      // A path-carrying upload whose every file already merged is a pure retry:
      // nothing to append, so return the same row untouched.
      if (audioPaths.isNotEmpty && newWalPaths.isEmpty) {
        return _json({'id': targetId, 'status': 'completed', 'discarded': false});
      }
      if (bodyId == null || bodyId.isEmpty || _conversations.get(targetId) == null) {
        // Where the capture joined an existing conversation, extend (not
        // replace) its bounds rather than turning the row into two fragments.
        final target = _conversations.get(targetId);
        final bounds = target == null
            ? (startedAt: startedAt, finishedAt: finishedAt)
            : mergedBounds(
                existingStart: target.startedAt,
                existingFinish: target.finishedAt,
                start: startedAt,
                end: finishedAt,
              );
        final c = Conversation(
          id: targetId,
          startedAt: bounds.startedAt,
          finishedAt: bounds.finishedAt,
          status: 'completed',
          source: body['source'] as String? ?? 'desktop',
          language: body['language'] as String? ?? 'zh',
          title: target?.title ?? body['title'] as String?,
          visibility: target?.visibility ?? 'private',
          transcript: target == null ? segs : [...?target.transcript, ...segs],
          // A places-carrying chunk keeps the first place it saw; later ones in
          // the same recording are the same room. Keep the target's place when
          // the merge joined an existing row.
          geolocation: target?.geolocation ?? geolocation,
        );
        _conversations.upsert(c);
        _conversations.replaceSegments(targetId, [...?target?.transcript, ...segs]);
      } else {
        // D-B7c-2: a later WAL group's segments append to the conversation
        // found by the merge window, but the row kept the first group's
        // started_at/finished_at — so finished_at stayed at first-start + one
        // chunk while the transcript's max(end) had long passed it, pushing
        // later groups outside the ±120 s window. Widen the bounds to the union
        // of the existing span and this group's real capture span (only when the
        // client sent true recording times — processing-time uploads never move
        // a row's bounds).
        final existing = _conversations.get(targetId);
        if (existing != null) {
          final widen = body['started_at'] is String;
          final bounds = widen
              ? mergedBounds(
                  existingStart: existing.startedAt,
                  existingFinish: existing.finishedAt,
                  start: startedAt,
                  end: finishedAt,
                )
              : (startedAt: existing.startedAt, finishedAt: existing.finishedAt);
          // A later chunk may be the first to carry a place; keep it once.
          final place = existing.geolocation ?? geolocation;
          if (widen || (existing.geolocation == null && geolocation != null)) {
            _conversations.upsert(
              Conversation(
                id: existing.id,
                startedAt: bounds.startedAt,
                finishedAt: bounds.finishedAt,
                status: existing.status,
                source: existing.source,
                language: existing.language,
                title: existing.title,
                visibility: existing.visibility,
                discarded: existing.discarded,
                geolocation: place,
              ),
            );
          }
        }
        // D-B7c-6: a continuing chunk's segments are timed relative to its OWN
        // 60 s WAL, so appending them verbatim replays [0..60] on top of the
        // first chunk's [0..60] — duplicate lines at the same start plus the
        // overlapping windows the B7c run saw. Offset this chunk's segments by
        // the existing transcript's last end (the sync lane already does this at
        // its append), so the merged transcript reads one continuous timeline.
        final existingSegs = _conversations.segments(targetId);
        // D-B13-1/-2 (M10-notes4 §2): when this conversation's kept audio is all
        // from the batch lanes, continue the transcript at the accumulated
        // artifact second so a later chunk's line starts exactly where its audio
        // sits. If it holds any live PCM16 row, keep the transcript-last-end
        // offset as before (that conversation reads on the created_at basis).
        final offset =
            _conversations.batchAudioOffset(targetId) ?? (existingSegs.isEmpty ? 0.0 : existingSegs.last.end);
        _conversations.appendSegments(targetId, [
          for (final s in segs)
            if (offset == 0)
              s
            else
              TranscriptSegment(
                text: s.text,
                isUser: s.isUser,
                start: offset + s.start,
                end: offset + s.end,
                speaker: s.speaker,
                speakerId: s.speakerId,
                personId: s.personId,
                id: s.id,
                speakerIdScope: s.speakerIdScope,
                speakerLabelSource: s.speakerLabelSource,
              ),
        ]);
      }
      // D-B7c-2 (remaining): the row must cover every segment it stores — the
      // client's finished_at can trail the last segment's end (tablet 此手机 A:
      // 137.88 s vs 138.72 s). Settle finished_at to started_at + max(end), so
      // finished_at is never earlier than the transcript's last line.
      final settled = _conversations.get(targetId);
      if (settled != null) {
        final ends = [for (final s in _conversations.segments(targetId)) s.end];
        final fixedFinish = settleFinishedAt(settled.startedAt, settled.finishedAt ?? settled.startedAt, ends);
        if (settled.finishedAt == null || fixedFinish.isAfter(settled.finishedAt!)) {
          _conversations.upsert(
            Conversation(
              id: settled.id,
              startedAt: settled.startedAt,
              finishedAt: fixedFinish,
              status: settled.status,
              source: settled.source,
              language: settled.language,
              title: settled.title,
              visibility: settled.visibility,
              discarded: settled.discarded,
              geolocation: settled.geolocation,
            ),
          );
        }
      }
      // D-B7b-5: the on-device phone lane now hands us the WAL files it
      // transcribed. Reference them (no second copy) so the conversation has
      // audio for `audio_files`/`recording`, diarization and voiceprints while
      // the app keeps the WAL under its own retention; the row is dropped when
      // the file is gone. A path-less upload (desktop) keeps no audio, as before.
      // D-B7d-2: only files not already merged contribute a reference; the file
      // ledger records each so a re-hand of the same WAL skips it next time.
      for (final p in newWalPaths) {
        _conversations.appendConversationAudio(targetId, Uint8List(0), sampleRate: 16000, codec: 'wal', sourcePath: p);
        _rememberWalFileMerged(p, targetId);
      }
      await _applyDiarization(targetId);
      await _autoLabelSpeakers(targetId);
      await _indexConversation(targetId);
      return _json({'id': targetId, 'status': 'completed', 'discarded': false});
    }

    final convId = _match(path, 'v1/conversations/');
    if (convId != null) {
      // sub-resources: {id}/<tail>
      final slash = convId.indexOf('/');
      final id = slash < 0 ? convId : convId.substring(0, slash);
      final tail = slash < 0 ? '' : convId.substring(slash + 1);

      if (tail.isEmpty) {
        if (method == 'GET') {
          final c = _conversations.get(id);
          return c == null ? _json({'detail': 'Conversation not found'}, status: 404) : _json(c.toJson());
        }
        if (method == 'DELETE') {
          final cascade = req.url.queryParameters['cascade'] == 'true';
          _conversations.delete(id, cascade: cascade);
          _semanticIndex.remove(id);
          _voiceprints.clearClusterPrints(id);
          _db.db.execute('DELETE FROM speech_samples WHERE conversation_id = ?', [id]);
          return Response(204);
        }
      }
      if (tail == 'finalize' && method == 'POST') {
        final c = _conversations.get(id);
        if (c == null) return _json({'detail': 'Conversation not found'}, status: 404);
        // Speaker labels first: the pipeline's notes read the transcript.
        await _applyDiarization(id);
        await _autoLabelSpeakers(id);
        final result = await _pipeline.process(id);
        await _indexConversation(id);
        return _json({
          ..._conversations.toWire(id),
          'pipeline': {'processed': result.processed, 'memories': result.memories, 'action_items': result.actionItems},
        });
      }
      if (tail == 'reprocess' && method == 'POST') {
        final q = req.url.queryParameters;
        final appId = q['app_id'];
        if (appId != null && appId.isNotEmpty) {
          final updated = await _pipeline.processApp(id, appId);
          if (updated == null) {
            return _json({'detail': 'App not found'}, status: 404);
          }
          return _json({'status': 'ok', 'app_result': updated});
        }
        final result = await _pipeline.process(id);
        if (!result.processed) {
          return _json({'detail': 'Conversation not found'}, status: 404);
        }
        return _json({'status': 'ok', 'memories': result.memories, 'action_items': result.actionItems});
      }
      if (tail == 'title' && method == 'PATCH') {
        final body = await _body(req);
        final title = body['title'] as String?;
        final c = _conversations.get(id);
        if (c == null) return _json({'detail': 'Conversation not found'}, status: 404);
        _conversations.upsert(
          Conversation(
            id: c.id,
            startedAt: c.startedAt,
            finishedAt: c.finishedAt,
            status: c.status,
            source: c.source,
            language: c.language,
            title: title,
            visibility: c.visibility,
            discarded: c.discarded,
            geolocation: c.geolocation,
          ),
        );
        await _indexConversation(id);
        return _json({'status': 'ok', 'title': title});
      }
      if (tail == 'visibility' && method == 'PATCH') {
        final body = await _body(req);
        return _json({'status': 'ok', 'visibility': body['visibility']});
      }
      if (tail == 'starred' && method == 'PATCH') {
        final body = await _body(req);
        return _json({'status': 'ok', 'starred': body['starred'] ?? false});
      }
    }

    return _json({'detail': 'Not Found', 'path': path}, status: 404);
  }

  static String? _match(String path, String prefix) => path.startsWith(prefix) ? path.substring(prefix.length) : null;

  /// The location the cloud phone-mic lane attaches to an upload via the
  /// `X-Omi-Conversation-Geolocation` header (same wire the live path uses).
  Map<String, dynamic>? _syncUploadGeolocation(Request req) {
    final raw = req.headers['x-omi-conversation-geolocation'];
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  String _userVoice() => _db.getSetting('assistant_voice') ?? kDefaultAssistantVoice;

  /// Handles both client shapes the 小蜗 backend accepts:
  /// - `application/octet-stream` raw PCM (desktop PTT), query `sample_rate`,
  ///   `channels`, `language`;
  /// - `multipart/form-data` with a `file` part (mobile), forwarded as-is.
  Future<Response> _transcribe(Request req) async {
    final contentType = req.headers['content-type'] ?? '';
    final bytes = await _readAll(req);
    if (bytes.isEmpty) {
      return _json({'detail': 'No audio data provided'}, status: 400);
    }
    try {
      SttResult result;
      if (contentType.contains('application/octet-stream')) {
        final q = req.url.queryParameters;
        result = await _stt.transcribePcm(
          bytes,
          sampleRate: int.tryParse(q['sample_rate'] ?? '') ?? 16000,
          channels: int.tryParse(q['channels'] ?? '') ?? 1,
          language: q['language'],
        );
      } else {
        result = await _stt.transcribeMultipart(bytes, contentType);
      }
      return _json({
        'transcript': result.text,
        'language': result.language,
        'segments': result.segments.map((s) => s.toJson()).toList(),
      });
    } on SttException catch (e) {
      return _json({'detail': 'stt unavailable: ${e.message}'}, status: 503);
    }
  }

  /// `POST /v2/sync-local-files`: the WAL upload the phone-mic batch lane
  /// uses. Every `files` part is a framed-opus `.bin` blob; each is decoded to
  /// PCM16, transcribed through the same local STT `/v4/listen` uses, and
  /// minted/continued as a conversation via the from-segments chain. The job
  /// runs synchronously and its result is stored under the job id for the
  /// client's poll (`GET /v2/sync-local-files/{job_id}`).
  ///
  /// This backend shares the Flutter UI isolate, so neither the opus decode
  /// (worker) nor STT (the surface's own worker) may hold it for long. Silence
  /// is dropped before STT and filler-shaped hallucinations after it, so room
  /// noise never mints a conversation. A failure is reported as
  /// `failed`/`partial_failure` with a reason code the client's retry policy
  /// understands, never as `completed`; a re-sent file is recognised by name
  /// and skipped, so a retried batch never duplicates what already landed.
  Future<Response> _syncLocalFilesUpload(Request req) async {
    final q = req.url.queryParameters;
    final bytes = await _readAll(req);
    final jobId = 'sync-${_uuid.v4()}';
    final errors = <String>[];
    final newMemories = <String>[];
    final updatedMemories = <String>[];
    final failures = <SyncFileFailure>[];
    final skippedDetails = <Map<String, Object>>[];
    var totalSegments = 0;
    var failedSegments = 0;
    var skippedSilence = 0;
    var duplicates = 0;
    List<SyncUploadFile> files = const [];
    try {
      files = parseMultipartFiles(bytes, req.headers['content-type'] ?? '');
    } on FormatException catch (e) {
      failedSegments++;
      failures.add(SyncFileFailure.invalidInput);
      errors.add('upload: ${e.message}');
    }
    final queryConversationId = (q['conversation_id'] ?? '').trim();
    // Log + record each WAL a drop gate throws away (D-B10-2). The four gates
    // themselves and their order are owner-locked (`isSilentEnergy`, and after
    // STT `text.isEmpty` / `hasNoWords` / `isNoiseHallucination`); this only
    // leaves evidence of which one fired. No transcript content, no keys — the
    // log line is fixed-shape and the job field only adds numbers.
    void recordSyncDrop(String check, SyncUploadFile file, DecodedWalAudio audio, int textChars) {
      // 16 kHz mono PCM16: 32 000 bytes per second — the decoded duration.
      final seconds = audio.pcm16.length ~/ 32000;
      final energy = audio.energy;
      final line =
          '[sync-drop] check=$check file=${file.filename} seconds=$seconds '
          'mean_abs=${energy.meanAbs} loudest_second_mean_abs=${energy.loudestSecondMeanAbs} text_chars=$textChars';
      stderr.writeln(line);
      skippedDetails.add({
        'check': check,
        'file': file.filename,
        'seconds': seconds,
        'mean_abs': energy.meanAbs,
        'loudest_second_mean_abs': energy.loudestSecondMeanAbs,
        'text_chars': textChars,
      });
    }

    // Every recognizer hop this batch ran (M8b): one entry per WAL per engine
    // tried, in file order. Fixed shape, no transcript text, no keys; the job
    // result only adds it (B12 reads it from GET /v2/sync-local-files/{job_id}).
    // Request-local, so two uploads running at once never interleave.
    final sttCalls = <Map<String, Object?>>[];
    var currentFile = '-';
    // A test's injected surface serves unchanged (it has no chain to log); the
    // real chain is wrapped so each hop is tagged with the WAL being transcribed.
    // D-B12-3 乙 (owner 2026-12-12): the WAL sync upload leads with the local
    // models (`skipSystem`), like the live window, because on MIUI the phone's
    // system recognizer answered empty on long/near-clipped clips. Each hop
    // still writes a `[stt-call]` record and the job result's `stt_calls`.
    final syncStt = _sttInjected
        ? _stt
        : _providers.sttSurfaceWithLog((r) {
            final withFile = r.withFile(currentFile);
            // Both destinations the brief asks for: a logcat line B12 greps
            // (`[stt-call]`) and the job result field it reads back.
            stderr.writeln(withFile.toLogLine());
            sttCalls.add(withFile.toJson());
          }, skipSystem: true);

    // Every conversation this batch touched. Its kept capture (when diar is
    // on), speaker labels and search index are settled once per id after the
    // whole batch lands, so several WAL files that join one conversation are
    // diarized as one capture rather than one file at a time.
    final touched = <String>{};
    for (final file in files) {
      final conversationId = queryConversationId.isNotEmpty
          ? queryConversationId
          : (_manifestConversationId(file.filename) ?? walConversationId(file.filename));
      final ledgerId = 'sync_file:${file.filename}';
      currentFile = file.filename;
      try {
        if (_syncFileAlreadyHandled(ledgerId)) {
          duplicates++;
          continue;
        }
        final frames = parseWalFrames(file.bytes);
        if (frames.isEmpty) throw const FormatException('no frames');
        final audio = _injectedOpusDecoder
            ? decodeWalFramesToPcm(frames, _opusDecoderFactory())
            : await decodeWalAudioInWorker(frames);
        if (isSilentEnergy(audio.energy)) {
          recordSyncDrop('silent_energy', file, audio, 0);
          skippedSilence++;
          _rememberSyncFile(ledgerId, null, jobId);
          continue;
        }
        final result = await syncStt.transcribePcm(
          audio.pcm16,
          sampleRate: 16000,
          channels: 1,
          language: q['language'],
        );
        final text = result.text.trim();
        if (text.isEmpty || hasNoWords(text) || isNoiseHallucination(audio.energy, text)) {
          final check = text.isEmpty
              ? 'empty_text'
              : hasNoWords(text)
              ? 'no_words'
              : 'noise_hallucination';
          recordSyncDrop(check, file, audio, text.runes.length);
          skippedSilence++;
          _rememberSyncFile(ledgerId, null, jobId);
          continue;
        }
        // D-B7-6: join a nearby conversation on capture time (upstream omi's
        // ±120s rule). The resolved id overrides this file's per-WAL id so the
        // batch's later post-pass redoes diar/index/title over the merged spans.
        final mergedId = await _joinConversationForCapture(
          conversationId,
          file.filename,
          audio.pcm16,
          geolocation: _syncUploadGeolocation(req),
        );
        final mergeTargetId = mergedId ?? conversationId;
        _rememberSyncFile(ledgerId, mergeTargetId, jobId);
        final existing = _conversations.segments(mergeTargetId);
        // D-B13-1/-2 (M10-notes4 §2): a synced chunk joins on the accumulated
        // artifact second only when the conversation's kept audio is all from
        // the batch lanes — then its line starts exactly where its audio sits.
        // Capture that length BEFORE this file lands. A conversation holding a
        // live PCM16 row keeps the transcript-last-end offset as before.
        final beforeSeconds = _conversations.batchAudioOffset(mergeTargetId);
        // Keep the capture so the conversation's audio_files/recording come
        // true and the speakers can be diarized + voiceprinted from the real
        // audio (Q features). Stored as WAL-framed Opus (~8× smaller) instead of
        // a second raw PCM copy — the retention sweep and every reader decode
        // it, and the app already keeps the WAL only if this build never saw it.
        // Falls back to raw PCM when libopus is absent.
        if (audio.pcm16.isNotEmpty) {
          _conversations.appendConversationAudioCompressed(mergeTargetId, audio.pcm16, sampleRate: 16000);
        }
        final offset = beforeSeconds ?? (existing.isEmpty ? 0.0 : existing.last.end);
        final seconds = audio.pcm16.length / 32000; // 16k mono PCM16
        final segs = [
          for (final s in result.segments)
            TranscriptSegment(
              text: s.text,
              // Only the owner's voice counts as the owner. With no owner
              // voiceprint nobody is the owner (D-B7b-1); a phone mic captures
              // mostly other people, so a blanket `is_user: true` was wrong.
              // Auto-labeling below assigns each speaker to a person.
              isUser: false,
              start: offset + s.start,
              end: offset + s.end,
              speaker: (s.speaker == null || s.speaker!.isEmpty) ? 'SPEAKER_00' : s.speaker!,
            ),
          if (result.segments.isEmpty)
            TranscriptSegment(text: text, isUser: false, start: offset, end: offset + seconds, speaker: 'SPEAKER_00'),
        ];
        final now = DateTime.now();
        if (existing.isEmpty) {
          // Bounds come from the WAL's capture time (D-B7-6); a name with no
          // parseable epoch falls back to processing time, as before.
          final captureStart = walRecordingStart(file.filename);
          final startedAt = captureStart ?? now.subtract(Duration(milliseconds: (seconds * 1000).round()));
          final finishedAt = captureStart == null
              ? now
              : captureStart.add(Duration(milliseconds: (seconds * 1000).round()));
          _conversations.upsert(
            Conversation(
              id: mergeTargetId,
              startedAt: startedAt,
              finishedAt: finishedAt,
              status: 'completed',
              source: 'phone',
              language: result.language ?? 'zh',
              transcript: segs,
              geolocation: _syncUploadGeolocation(req),
            ),
          );
          _conversations.replaceSegments(mergeTargetId, segs);
          newMemories.add(mergeTargetId);
        } else {
          // Extend the joined conversation's bounds to the union so a later
          // file still finds it under the merge window.
          final captureStart = walRecordingStart(file.filename);
          if (captureStart != null) {
            final existingConv = _conversations.get(mergeTargetId);
            if (existingConv != null) {
              final bounds = mergedBounds(
                existingStart: existingConv.startedAt,
                existingFinish: existingConv.finishedAt,
                start: captureStart,
                end: captureStart.add(Duration(milliseconds: (seconds * 1000).round())),
              );
              _conversations.upsert(
                Conversation(
                  id: existingConv.id,
                  startedAt: bounds.startedAt,
                  finishedAt: bounds.finishedAt,
                  status: existingConv.status,
                  source: existingConv.source,
                  language: existingConv.language,
                  title: existingConv.title,
                  visibility: existingConv.visibility,
                  discarded: existingConv.discarded,
                  // D-B10-1: keep the place the row already has; a row with
                  // none adopts this upload's place (same `existing ?? new`
                  // rule the from-segments lane uses).
                  geolocation: existingConv.geolocation ?? _syncUploadGeolocation(req),
                ),
              );
            }
          }
          _conversations.appendSegments(mergeTargetId, segs);
          updatedMemories.add(mergeTargetId);
        }
        touched.add(mergeTargetId);
        totalSegments += segs.length;
      } on SttException catch (e) {
        failedSegments++;
        failures.add(SyncFileFailure.sttUnavailable);
        errors.add('${file.filename}: $e');
      } on FormatException catch (e) {
        failedSegments++;
        failures.add(SyncFileFailure.invalidInput);
        errors.add('${file.filename}: $e');
      } catch (e) {
        failedSegments++;
        failures.add(SyncFileFailure.other);
        errors.add('${file.filename}: $e');
      }
    }
    // Every file counts as one processed segment, so a batch that was all
    // silence still reads as complete rather than "nothing ran".
    final handledSegments = totalSegments + skippedSilence + duplicates;
    final jobStatus = failedSegments == 0
        ? 'completed'
        : handledSegments > 0
        ? 'partial_failure'
        : 'failed';
    final reasonCode = jobStatus == 'failed' ? syncFailureReasonCode(failures) : null;
    final status = {
      'job_id': jobId,
      'status': jobStatus,
      'lane': 'fresh',
      'poll_after_ms': 500,
      'total_files': files.length,
      'total_segments': handledSegments,
      'processed_segments': handledSegments + failedSegments,
      'successful_segments': handledSegments,
      'failed_segments': failedSegments,
      'skipped_silence': skippedSilence,
      'skipped_details': skippedDetails,
      'stt_calls': sttCalls,
      'duplicate_segments': duplicates,
      'reason_code': ?reasonCode,
      'result': {
        'new_memories': newMemories,
        'updated_memories': updatedMemories,
        'failed_segments': failedSegments,
        'total_segments': handledSegments,
        'errors': errors,
      },
    };
    _db.db.execute(
      'INSERT INTO sync_ledger (id, kind, created_at, payload) VALUES (?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET payload=excluded.payload',
      [jobId, 'sync_job', DateTime.now().toIso8601String(), jsonEncode(status)],
    );
    // Title/overview/memories: the notes chain runs after the reply so the
    // upload never waits on the local LLM. The transcript is already durable
    // and readable (`home_step: ready`); a failed run leaves the detail
    // page's retry. `touched` already equals {new ∪ updated} (silence/dedup
    // files add nothing), and also drives the offline Q pass below.
    for (final id in touched) {
      unawaited(Future<void>.delayed(Duration.zero, () => _processSyncedConversation(id)));
    }
    return _json({
      'job_id': jobId,
      'status': 'queued',
      'lane': 'fresh',
      'poll_after_ms': 500,
      'total_files': files.length,
      'total_segments': handledSegments + failedSegments,
    }, status: 202);
  }

  /// Joins an upstream-omi-style "nearby conversation" for a sync upload
  /// (D-B7-6): the file's capture time comes from its WAL name (`_<timerStart>`
  /// seconds), the span from its decoded PCM length. When an existing
  /// conversation's bounds fall within the ±120 s window, this recording joins
  /// it — the returned id is that conversation's. Otherwise the caller mints a
  /// new one under [ownId]. Bounds of the joined conversation are widened to the
  /// union so a later file still finds it; the batch's post-pass then redoes
  /// diarization/index/title over the whole merged span.
  Future<String?> _joinConversationForCapture(
    String ownId,
    String filename,
    Uint8List pcm16, {
    Map<String, dynamic>? geolocation,
  }) async {
    final start = walRecordingStart(filename);
    if (start == null) return null; // unknown capture time -> mint, as before
    final seconds = pcm16.length / 32000;
    final end = start.add(Duration(milliseconds: (seconds * 1000).round()));
    final candidate = selectMergeTarget(_conversations.mergeCandidates(start, end), start: start, end: end);
    if (candidate == null || candidate.id == ownId) return null;
    final bounds = mergedBounds(
      existingStart: candidate.startedAt,
      existingFinish: candidate.finishedAt,
      start: start,
      end: end,
    );
    final existing = _conversations.get(candidate.id);
    if (existing == null) return null;
    _conversations.upsert(
      Conversation(
        id: existing.id,
        startedAt: bounds.startedAt,
        finishedAt: bounds.finishedAt,
        status: existing.status,
        source: existing.source,
        language: existing.language,
        title: existing.title,
        visibility: existing.visibility,
        discarded: existing.discarded,
        // D-B10-1: widening a joined conversation's bounds must not drop its
        // place. Keep the row's; only when it has none adopt this upload's.
        geolocation: existing.geolocation ?? geolocation,
      ),
    );
    return candidate.id;
  }

  /// Whether a file by this ledger id was already handled — transcribed into a
  /// conversation that still exists, or judged silence. A conversation the
  /// user deleted since makes its file transcribable again.
  bool _syncFileAlreadyHandled(String ledgerId) {
    final rows = _db.db.select('SELECT payload FROM sync_ledger WHERE id = ? AND kind = ?', [ledgerId, 'sync_file']);
    if (rows.isEmpty) return false;
    try {
      final payload = jsonDecode(rows.first['payload'] as String) as Map;
      final conversationId = payload['conversation_id'] as String?;
      if (conversationId == null) return true;
      return _db.db.select('SELECT 1 FROM conversations WHERE id = ?', [conversationId]).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  void _rememberSyncFile(String ledgerId, String? conversationId, String jobId) {
    _db.db.execute(
      'INSERT INTO sync_ledger (id, kind, created_at, payload) VALUES (?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET payload=excluded.payload',
      [
        ledgerId,
        'sync_file',
        DateTime.now().toIso8601String(),
        jsonEncode({'conversation_id': conversationId, 'job_id': jobId}),
      ],
    );
  }

  /// Whether the on-device lane already merged this WAL file into [conversationId].
  /// The from-segments dedupe (D-B7d-2) keys on the WAL file so a re-hand of the
  /// same file never appends its segments or audio a second time. Serving only
  /// while the conversation still exists: once it is deleted the file becomes
  /// transcribable again (mirrors _syncFileAlreadyHandled).
  bool _walFileAlreadyMerged(String path, String conversationId) {
    if (path.isEmpty) return false;
    final rows = _db.db.select('SELECT payload FROM sync_ledger WHERE id = ? AND kind = ?', [
      'wal_file:$path',
      'sync_file',
    ]);
    if (rows.isEmpty) return false;
    try {
      final payload = jsonDecode(rows.first['payload'] as String) as Map;
      final cid = payload['conversation_id'] as String?;
      if (cid != conversationId) return false;
      return _db.db.select('SELECT 1 FROM conversations WHERE id = ?', [cid]).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  void _rememberWalFileMerged(String path, String conversationId) {
    _db.db.execute(
      'INSERT INTO sync_ledger (id, kind, created_at, payload) VALUES (?, ?, ?, ?) '
      'ON CONFLICT(id) DO UPDATE SET payload=excluded.payload',
      [
        'wal_file:$path',
        'sync_file',
        DateTime.now().toIso8601String(),
        jsonEncode({'conversation_id': conversationId}),
      ],
    );
  }

  Future<void> _processSyncedConversation(String id) async {
    try {
      // Speaker labels from the kept capture first: the pipeline's notes read
      // the transcript, and auto-labeling needs the diarized clusters. Both are
      // inert without local-diar active or with no kept audio, so this is a
      // no-op on a plain sync.
      await _applyDiarization(id);
      await _autoLabelSpeakers(id);
      await _pipeline.process(id);
      // Index after the notes land so the title/overview it wrote is searchable
      // (the from-segments and finalize lanes do the same). Best-effort.
      await _indexConversation(id);
    } catch (_) {
      // The transcript is durable; notes can be retried from the page.
    }
  }

  /// Conversation id a capture manifest claimed for this WAL filename, if any.
  String? _manifestConversationId(String filename) {
    final rows = _db.db.select("SELECT payload FROM sync_ledger WHERE kind = 'manifest' ORDER BY created_at DESC");
    for (final r in rows) {
      try {
        final payload = jsonDecode(r['payload'] as String) as Map<String, dynamic>;
        final files = (payload['files'] as List?) ?? const [];
        if (files.any((f) => f == filename)) {
          return payload['conversation_id'] as String?;
        }
      } catch (_) {
        // Malformed manifest rows are skipped, never fatal.
      }
    }
    return null;
  }

  static Future<Uint8List> _readAll(Request req) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in req.read()) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// Persists the user turn, streams the LLM answer as 小蜗 SSE frames
  /// (`data: <delta>`, then `message:` / `done:` with the full wire message),
  /// and stores the assistant turn.
  ///
  /// When the body declares `device_tools`, the answer runs as a prompt-level
  /// tool loop (the on-device model has no native tool-calling): each round
  /// streams as `data:` frames; a round that parses as a tool call is sent to
  /// the client as a `tool:` frame and the loop waits for the POSTed result
  /// (fail-open on timeout) before running another round.
  Future<Response> _sendChatMessage(Request req) async {
    final q = req.url.queryParameters;
    final sessionId = q['chat_session_id'];
    final data = await _body(req);
    final text = (data['text'] as String? ?? '').trim();
    if (text.isEmpty) return _json({'detail': 'text must not be empty'}, status: 400);

    final messageId = _uuid.v4();
    _chat.insertMessage(
      ChatMessage(id: messageId, role: 'user', text: text, createdAt: DateTime.now(), chatSessionId: sessionId),
    );
    // D-B13-3 (M10): one logcat line per chat turn so B14 can see the turn was
    // received, how many provider calls it made, and whether it ended or timed
    // out — without the message text or any key. The turn index is per session.
    final turnNo = _chatTurnCounts.update(sessionId ?? '-', (n) => n + 1, ifAbsent: () => 1);
    final turnClock = DateTime.now();
    final turnTag = 'conv=${sessionId ?? '-'} turn=$turnNo';

    // Client-declared tools, filtered to the catalog: only these names get a
    // tool frame. An empty list keeps the plain single-round stream.
    final toolNames = (data['device_tools'] as List? ?? const [])
        .whereType<String>()
        .where((name) => deviceToolCatalog.any((t) => t.name == name))
        .toSet();
    final tools = deviceToolCatalog.where((t) => toolNames.contains(t.name)).toList();
    // Server-side MCP tools of enabled registered apps: the model may call
    // these without a client round trip — the backend proxies them.
    final mcpTools = _conversations.enabledMcpTools();
    // Server-side agent tools (memory + conversation search): the chat path
    // offers these regardless of what the client device declares, so "did I
    // ever mention X" reaches the semantic conversation index instead of a
    // title-only list (D-B7b-2). They run here, never on the device.
    final serverAgentTools = _extra.chatToolSpecs(const {
      'search_conversations',
      'search_conversation_chunks',
      'get_conversations',
      'search_memories',
      'get_memories',
    });
    final toolSpecs = [
      for (final t in tools) DeviceToolSpec(name: t.name, description: t.description, inputSchema: t.inputSchema),
      for (final t in serverAgentTools)
        DeviceToolSpec(name: t.name, description: t.description, inputSchema: t.inputSchema),
      for (final t in mcpTools)
        DeviceToolSpec(
          name: '${t.tool['name']}',
          description: '${t.tool['description'] ?? ''}',
          inputSchema: t.tool['parameters'] is Map
              ? Map<String, dynamic>.from(t.tool['parameters'] as Map)
              : const {'type': 'object'},
        ),
    ];

    // Deterministic recall: on a "did I mention X" style question, run the
    // conversation search now and hand the hits to the model in the system
    // prompt. Relying on the model to call the search tool failed on weak
    // on-device models (B10/B11 answered "没提到过" without calling it, D-B11-1);
    // the tool stays available, but the retrieval no longer depends on the
    // model choosing to use it.
    var recallContext = '';
    if (looksLikeRecallQuestion(text)) {
      try {
        final hits = await _extra.runChatTool('search_conversation_chunks', {'query': text, 'limit': 5});
        if (hits != null && hits.trim().isNotEmpty) recallContext = hits.trim();
      } catch (_) {
        // Search is best-effort; a failure just leaves the model to its tools.
      }
    }

    final messages = [
      {
        'role': 'system',
        'content': [
          _systemPrompt(),
          if (toolSpecs.isNotEmpty) toolProtocolPrompt(toolSpecs),
          if (recallContext.isNotEmpty)
            '\n## 可能相关的历史对话片段\n以下是用户此前提到的、与本次问题最相关的对话片段，'
                '请优先据此回答（用户问以前说过什么时，必须结合这些片段，确有相关就明确说明）：\n$recallContext',
        ].join('\n'),
      },
      ..._chat.contextMessages(chatSessionId: sessionId),
    ];

    final full = StringBuffer();
    // Call ids this stream registered, so a closed/cancelled stream cleans up
    // its own pendings without touching a concurrent stream's.
    final myCallIds = <String>{};

    // M9 §5 (owner 2026-12-12): a question that explicitly asks what is on the
    // screen is deterministic — the screen is read up front (a `read_screen`
    // tool frame the client answers) and the snapshot is fed to the model before
    // it answers, mirroring the recall pre-fetch. This depends on the client
    // declaring `read_screen`; without it the model answers as before.
    final wantsScreen = looksLikeScreenQuestion(text) && toolNames.contains('read_screen');

    /// Yields `: keep-alive` SSE comment lines every [_chatKeepAliveInterval]
    /// until the device-tool wait in [out] settles. D-B14-3: the tool wait
    /// used to be byte-silent, so a phone that answered slowly (or at all after
    /// the client's 60 s inactivity limit) had the stream torn down under it.
    /// A timed-out wait resolves to `timed_out`, as the caller's catch did.
    Stream<String> awaitToolWithKeepAlive(String callId, Completer<Map<String, dynamic>> out) async* {
      unawaited(
        _awaitDeviceTool(callId)
            .then(out.complete, onError: (Object _) => out.complete({'ok': false, 'reason': 'timed_out'})),
      );
      while (!out.isCompleted) {
        await Future.any<void>([
          out.future.then<void>((_) {}, onError: (Object _) {}),
          Future<void>.delayed(_chatKeepAliveInterval),
        ]);
        if (!out.isCompleted) yield _sseLine(':', 'keep-alive');
      }
    }

    Stream<String> emit() async* {
      print('[chat-turn] $turnTag received read_screen_frame=${wantsScreen ? 'sent' : 'none'}');
      try {
        if (wantsScreen) {
          final callId = _uuid.v4();
          myCallIds.add(callId);
          _pendingTools.register(callId);
          yield _sseLine(
            'tool: ',
            base64Encode(
              utf8.encode(jsonEncode({'call_id': callId, 'tool': 'read_screen', 'arguments': <String, dynamic>{}})),
            ),
          );
          Map<String, dynamic> result;
          final screenOut = Completer<Map<String, dynamic>>();
          await for (final line in awaitToolWithKeepAlive(callId, screenOut)) {
            if (line.isNotEmpty) yield line;
          }
          result = await screenOut.future;
          final capped = _capScreenSnapshot(result);
          final cappedBytes = utf8.encode(jsonEncode(capped)).length;
          print('[chat-turn] $turnTag screen_frame=result bytes=$cappedBytes');
          messages.add({
            'role': 'user',
            'content':
                '用户问的是当前屏幕上的内容。工具 read_screen 返回: ${jsonEncode(capped)}'
                '\n请据此回答；若结果说明无障碍未开启，就引导用户去开启，不要凭空猜测屏幕内容。',
          });
        }
        for (var round = 0; ; round++) {
          full.clear();
          if (toolSpecs.isEmpty) {
            // No tools: the legacy incremental stream, byte-identical.
            await for (final delta in _llm.stream(messages)) {
              full.write(delta);
              yield _sseLine('data: ', delta.replaceAll('\n', '__CRLF__'));
            }
          } else {
            // Tool rounds read the full reply and replay it as one frame. A
            // thinking model opens with a long think block that the stream
            // wrapper holds back until it closes, so an incremental SSE would
            // sit byte-silent for the whole generation (real-device defect
            // 2026-12-04: curl saw 0 bytes past 100 s while the same engine
            // answered non-streamed calls in seconds). `complete` strips the
            // think block up front, so each tool round always yields its text.
            //
            // D-B13-3 (M10): a screen snapshot makes the prompt big and the
            // model slow, so the whole round can exceed the client's 60 s
            // inactivity limit and the UI shows「响应耗时过长」. Emit an SSE
            // comment line (`: …`, which the client parser skips as ignorable)
            // every [_chatTurnKeepAlive] while the non-streamed call is in
            // flight, so the client's inactivity timer never fires.
            await for (final line in _completeWithKeepAlive(messages, _chatKeepAliveInterval, full)) {
              if (line.isNotEmpty) yield line;
            }
          }
          // No tools, a non-tool answer, or the last round: this text is final.
          if (toolSpecs.isEmpty || round >= _maxDeviceToolRounds - 1) break;
          final call = parseToolCall(full.toString());
          if (call == null) break;
          final name = call['tool'] as String;
          // A registered MCP tool runs here, server-side: no `tool:` frame
          // because the client cannot execute it.
          final mcp = mcpTools.where((t) => '${t.tool['name']}' == name).firstOrNull;
          if (mcp != null) {
            final args = call['arguments'] is Map
                ? Map<String, dynamic>.from(call['arguments'] as Map)
                : <String, dynamic>{};
            final text = await _extra.callMcpTool(url: mcp.url, tool: name, arguments: args);
            messages
              ..add({'role': 'assistant', 'content': full.toString()})
              ..add({
                'role': 'user',
                'content': '工具 $name 返回: ${jsonEncode({'ok': true, 'content': text})}',
              });
            if (round == _maxDeviceToolRounds - 2) {
              messages.add({'role': 'user', 'content': '工具调用次数已达上限，请直接用自然语言回答。'});
            }
            continue;
          }
          // A server-side agent tool (conversation/memory search) runs here too
          // — the model calls it directly and the semantic index answers, so the
          // client never needs a round trip (D-B7b-2).
          if (serverAgentTools.any((t) => t.name == name)) {
            final args = call['arguments'] is Map
                ? Map<String, dynamic>.from(call['arguments'] as Map)
                : <String, dynamic>{};
            final text = await _extra.runChatTool(name, args);
            messages
              ..add({'role': 'assistant', 'content': full.toString()})
              ..add({'role': 'user', 'content': '工具 $name 返回: $text'});
            if (round == _maxDeviceToolRounds - 2) {
              messages.add({'role': 'user', 'content': '工具调用次数已达上限，请直接用自然语言回答。'});
            }
            continue;
          }
          if (!toolNames.contains(name)) {
            // A hallucinated tool name: feed the failure back locally instead
            // of burning a client round trip that can only say unknown_tool.
            messages
              ..add({'role': 'assistant', 'content': full.toString()})
              ..add({'role': 'user', 'content': '工具 $name 返回: {"ok":false,"reason":"unknown_tool"}'});
            continue;
          }
          final callId = _uuid.v4();
          myCallIds.add(callId);
          _pendingTools.register(callId);
          yield _sseLine(
            'tool: ',
            base64Encode(utf8.encode(jsonEncode({'call_id': callId, 'tool': name, 'arguments': call['arguments']}))),
          );
          Map<String, dynamic> result;
          final toolOut = Completer<Map<String, dynamic>>();
          await for (final line in awaitToolWithKeepAlive(callId, toolOut)) {
            if (line.isNotEmpty) yield line;
          }
          // Fail-open: a silent client becomes a tool result the model can
          // answer around, instead of a dead SSE stream.
          result = await toolOut.future;
          messages
            ..add({'role': 'assistant', 'content': full.toString()})
            ..add({
              'role': 'user',
              'content': '工具 $name 返回: ${jsonEncode(name == 'read_screen' ? _capScreenSnapshot(result) : result)}',
            });
          if (round == _maxDeviceToolRounds - 2) {
            // One round left: tell the model to answer now, so the loop never
            // ends on a tool-call JSON as the user-visible answer.
            messages.add({'role': 'user', 'content': '工具调用次数已达上限，请直接用自然语言回答。'});
          }
        }
      } on LlmException catch (e) {
        // A missing route chain is a setup problem the user can fix (activate
        // a language model), not a server fault: give it a distinct code the
        // clients turn into an actionable message with a route to the cards.
        final code = e.noRoute ? 'provider_required' : 'server_error';
        yield _sseLine('error: ', jsonEncode({'error': code, 'message': e.message}));
        // Persist the failed turn so the chat history shows what happened
        // instead of leaving the user's message silently dangling (D-B11-3).
        // The user's message is inserted before the stream; without this row a
        // finished-but-failed replay reads as "no reply ever arrived".
        final failedText = e.noRoute ? '语言模型未激活。请在卡片页启用一个大语言模型后重试。' : '回复生成失败，请稍后重试。';
        _chat.insertMessage(
          ChatMessage(
            id: _uuid.v4(),
            role: 'ai',
            text: failedText,
            createdAt: DateTime.now(),
            chatSessionId: sessionId,
          ),
        );
        print('[chat-turn] $turnTag end=error ms=${DateTime.now().difference(turnClock).inMilliseconds}');
        return;
      } finally {
        _pendingTools.failAll(myCallIds);
      }
      final aiText = full.toString();
      final aiMessage = ChatMessage(
        id: _uuid.v4(),
        role: 'ai',
        text: aiText,
        createdAt: DateTime.now(),
        chatSessionId: sessionId,
      );
      _chat.insertMessage(aiMessage);
      final wire = _jsonEncode(aiMessage.toWire());
      yield _sseLine('message: ', base64Encode(utf8.encode(wire)));
      yield _sseLine('done: ', base64Encode(utf8.encode(wire)));
      print('[chat-turn] $turnTag end=ok ms=${DateTime.now().difference(turnClock).inMilliseconds}');
    }

    return Response.ok(
      emit().map((line) => utf8.encode(line)),
      headers: {'content-type': 'text/event-stream; charset=utf-8'},
      // SSE must leave dart:io's output buffer per frame, not at close: the
      // device tool loop parks this stream awaiting the client's result POST,
      // and the client can only answer a `tool:` frame it has actually
      // received. With the default buffered output the whole stream sits in
      // the socket buffer until close — a parked loop then deadlocks both
      // sides until the 180 s timeout (real-device defect 2026-12-04).
      context: {'shelf.io.buffer_output': false},
    );
  }

  /// Rounds in the device tool loop: three tool executions, the fourth round
  /// always the user-visible answer (search → propose → permission chains fit).
  static const _maxDeviceToolRounds = 4;

  /// Maps an OpenAI message onto the role/content pairs LlmSurface accepts.
  /// A `tool_calls` assistant turn (content null) keeps its calls as JSON
  /// text, and a `tool` turn becomes a prefixed user turn.
  static Map<String, String> _roleContent(Map e) {
    final role = e['role'] as String? ?? 'user';
    var content = e['content'];
    if ((content == null || content == '') && e['tool_calls'] != null) {
      content = jsonEncode(e['tool_calls']);
    }
    if (role == 'tool') return {'role': 'user', 'content': '工具结果: ${content ?? ''}'};
    return {'role': role, 'content': (content ?? '').toString()};
  }

  static String _systemPrompt() =>
      '你是「小蜗」，一位面向无障碍场景的随身对话与记忆助手。回答简洁、友好，'
      '在需要时主动给出可执行的建议。';

  /// `/v2/chat/completions` SSE as proper byte chunks: content deltas first,
  /// then — only when tools are active — the parsed tool_calls delta and a
  /// finish chunk. Without tools the stream keeps the legacy shape: content
  /// chunks only, no finish chunk.
  static Stream<Uint8List> _chatCompletionsStream(
    Stream<String> chunks, {
    List<dynamic> tools = const [],
    String model = 'deepseek-flash',
  }) async* {
    final full = StringBuffer();
    await for (final delta in chunks) {
      full.write(delta);
      yield utf8.encode(_sseDataChunk(delta));
    }
    if (tools.isEmpty) return;
    final calls = parseToolCalls(full.toString());
    if (calls == null) {
      yield utf8.encode(_sseDataChunk(null, finishReason: 'stop'));
    } else {
      yield utf8.encode(_sseLine('data: ', jsonEncode(toolCallDeltaChunk(model: model, calls: calls))));
      yield utf8.encode(_sseDataChunk(null, finishReason: 'tool_calls'));
    }
  }

  /// One SSE `data:` chunk line: a content delta, or (delta null) the
  /// terminal chunk carrying only the finish_reason.
  static String _sseDataChunk(String? delta, {String? finishReason}) => _sseLine(
    'data: ',
    jsonEncode({
      'id': 'chatcmpl-local',
      'object': 'chat.completion.chunk',
      'choices': [
        {
          'index': 0,
          'delta': delta == null ? <String, String>{} : {'content': delta},
          'finish_reason': finishReason,
        },
      ],
    }),
  );

  static String _sseLine(String prefix, String payload) => '$prefix$payload\n\n';

  /// How often a keep-alive SSE comment line (`: …`) rides the chat stream
  /// while a non-streamed tool round is generating. The client's per-chunk
  /// inactivity limit is 60 s (`streamInactivityTimeout`); 20 s keeps the
  /// connection well under it even when the model takes a while over a screen
  /// snapshot. The client skips `:`-prefixed lines (ignorable), so this is
  /// invisible to the UI.
  /// How long the backend waits for a device-tool result. The client's per-chunk
  /// inactivity limit is 60 s (`ApiClient.streamInactivityTimeout`); the wait
  /// must not exceed it, or the client tears the stream down while the backend
  /// is still parked. 50 s leaves the client's own 60 s margin intact and makes
  /// the backend fail-open before the client gives up (D-B13-3, M10-notes8 丙).
  static const _deviceToolTimeoutDefault = Duration(seconds: 50);

  /// Awaits a device-tool result, logging the wait outcome on logcat as
  /// `[device-tool] <delivered|late|timeout>`. `delivered` means the client's
  /// result POST landed before the wait ended; `timeout` that the `_deviceToolTimeout`
  /// (50 s) expired with no POST; `late` is printed from the POST side. No
  /// result content, no key (D-B14-3).
  Future<Map<String, dynamic>> _awaitDeviceTool(String callId) async {
    final at = _pendingTools.registeredAt(callId);
    try {
      return await _pendingTools.awaitResult(callId, _deviceToolTimeout);
    } on TimeoutException {
      print(
        '[device-tool] timeout call_id=$callId '
        'waited_ms=${at == null ? '-' : DateTime.now().difference(at).inMilliseconds}',
      );
      rethrow;
    }
  }

  static const _chatTurnKeepAlive = Duration(seconds: 20);

  /// Per-session chat turn counter for the `[chat-turn]` log (D-B13-3).
  final _chatTurnCounts = <String, int>{};

  /// Runs [complete] for this turn, emitting an SSE comment line (`: keep-alive`,
  /// which the client parser skips as ignorable) every [interval] while the
  /// non-streamed call is in flight, then the real `data:` frame for the reply.
  /// Keeps a slow screen-snapshot round (big prompt) under the client's 60 s
  /// inactivity limit so the UI does not show a spurious timeout (D-B13-3).
  /// Writes the reply text onto [full] for the caller's final message.
  Stream<String> _completeWithKeepAlive(
    List<Map<String, String>> messages,
    Duration interval,
    StringBuffer full,
  ) async* {
    final replyCompleter = Completer<LlmReply>();
    unawaited(
      _llm
          .complete(messages)
          .then(
            (r) {
              if (!replyCompleter.isCompleted) replyCompleter.complete(r);
            },
            onError: (Object e, StackTrace st) {
              if (!replyCompleter.isCompleted) replyCompleter.completeError(e, st);
            },
          ),
    );
    while (true) {
      // Race the reply against one keep-alive interval. A fast reply wins
      // immediately (no needless 20 s wait); a slow one gets a comment frame
      // each interval so the client's inactivity timer never fires.
      final raced = await Future.any<Object?>([
        replyCompleter.future,
        Future<void>.delayed(interval).then((_) => const _KeepAliveTick()),
      ]);
      if (raced is _KeepAliveTick) {
        yield _sseLine(':', 'keep-alive');
        continue;
      }
      final reply = raced as LlmReply;
      final text = reply.content;
      full.write(text);
      if (text.isNotEmpty) yield _sseLine('data: ', text.replaceAll('\n', '__CRLF__'));
      return;
    }
  }

  /// Upper bound on the read_screen snapshot fed back to the model, in UTF-8
  /// bytes of its JSON encoding. A full accessibility dump of a busy screen
  /// (400 nodes × ~18 fields) reaches tens of KB, inflating the prompt and
  /// slowing the round (D-B13-3); a flattened, text-only tree still answers
  /// 「屏幕上有什么」 (D-B14-3).
  static const _screenSnapshotMaxBytes = 6000;

  /// Node fields that carry what the model needs to answer a screen question.
  /// Everything else (`bounds`, `actionIds`, booleans, empty strings, view ids)
  /// is dropped before measuring. [XwA11yNodes.serialize] emits the full shape.
  static const _screenTextFields = ['text', 'contentDescription', 'tooltip', 'error', 'paneTitle'];

  /// Flattens and shrinks a read_screen snapshot to [_screenSnapshotMaxBytes]
  /// of UTF-8 JSON. The phone returns `{ok, screen:{package, nodes:[…], truncated?}}`
  /// with ~18 fields per node; the old cap only trimmed long strings in Maps
  /// (never into the `nodes` List) and compared character counts, so a real
  /// snapshot went through unchanged (D-B14-3). Now each node keeps only its
  /// non-empty text fields plus `clickable`/`editable` when true, and nodes are
  /// dropped from the tail (with `truncated: true`) until the encoded form
  /// fits.
  Map<String, dynamic> _capScreenSnapshot(Map<String, dynamic> result) {
    if (utf8.encode(jsonEncode(result)).length <= _screenSnapshotMaxBytes) return result;

    final screen = result['screen'];
    if (result['ok'] != true || screen is! Map) {
      // A failure payload (`{ok:false, reason, error}`) is short; leave the
      // reason intact and only mark that it was over the cap.
      return {...result, if (utf8.encode(jsonEncode(result)).length > _screenSnapshotMaxBytes) 'truncated': true};
    }

    final nodes = screen['nodes'];
    final flat = <List<Object?>>[];
    if (nodes is List) {
      // Flatten the tree: a node may carry a `children` list (the native walk
      // nests it), and the model needs the visible text, not the nesting.
      bool visit(dynamic raw) {
        if (raw is! Map) return false;
        var kept = false;
        final fields = <Object?>[
          for (final key in _screenTextFields)
            if (raw[key] is String && (raw[key] as String).isNotEmpty) raw[key],
          if (raw['clickable'] == true) 'clickable',
          if (raw['editable'] == true) 'editable',
        ];
        if (fields.isNotEmpty) {
          flat.add(fields);
          kept = true;
        }
        final children = raw['children'];
        if (children is List) {
          for (final child in children) {
            if (visit(child)) kept = true;
          }
        }
        return kept;
      }

      for (final node in nodes) {
        visit(node);
      }
    }

    final package = screen['package'];
    final keep = flat.length;
    Map<String, dynamic> build(int count) => {
      'ok': true,
      'screen': {
        'package': package,
        'nodes': flat.take(count).toList(),
        if (screen['truncated'] == true || count < flat.length) 'truncated': true,
      },
    };

    var out = build(keep);
    if (utf8.encode(jsonEncode(out)).length > _screenSnapshotMaxBytes) {
      // Binary-search the largest tail-cut that fits; a plain loop over up to
      // 400 nodes re-encodes too often.
      var lo = 0;
      var hi = keep;
      while (lo < hi) {
        final mid = (lo + hi + 1) ~/ 2;
        if (utf8.encode(jsonEncode(build(mid))).length <= _screenSnapshotMaxBytes) {
          lo = mid;
        } else {
          hi = mid - 1;
        }
      }
      out = build(lo);
      if (lo == 0) {
        out = {
          'ok': true,
          'screen': {'package': package, 'nodes': <Object?>[], 'truncated': true},
        };
      }
    }
    return out;
  }

  static String _jsonEncode(Object o) => jsonEncode(o);

  static const _memoryExtractPrompt =
      '从下面文本中抽取值得长期记住的事实，输出严格的 JSON 数组 ["事实1","事实2"]。'
      '若没有，输出 []。只输出 JSON。';

  /// App cards served to the client: the seeded catalog followed by every
  /// user-registered app (an MCP server), each card's `enabled` reflecting the
  /// persisted row (the user's toggles survive a restart).
  List<Map<String, dynamic>> _apps() {
    final enabled = _conversations.enabledAppIds().toSet();
    return [
      for (final a in _localApps) {...Map<String, dynamic>.from(a), 'enabled': enabled.contains(a['id'])},
      ..._conversations.registeredApps(),
    ];
  }

  static List<String> _memoryFromReply(String raw) {
    final start = raw.indexOf('[');
    final end = raw.lastIndexOf(']');
    if (start < 0 || end <= start) return const [];
    try {
      final decoded = jsonDecode(raw.substring(start, end + 1));
      return decoded is List ? decoded.map((e) => e.toString()).toList() : const [];
    } catch (_) {
      return const [];
    }
  }

  /// Gemini `{contents:[{parts:[{text}]}]}` → OpenAI role/content pairs.
  static List<Map<String, String>> _geminiMessages(Map<String, dynamic> body) {
    final contents = body['contents'] as List?;
    if (contents == null) {
      final prompt = body['prompt'] as String?;
      return [
        {'role': 'user', 'content': prompt ?? ''},
      ];
    }
    return contents.map((c) {
      final m = c as Map;
      final role = m['role'] as String? ?? 'user';
      final text = ((m['parts'] as List?) ?? const []).map((p) => (p as Map)['text']?.toString() ?? '').join('\n');
      return {'role': role == 'model' ? 'assistant' : 'user', 'content': text};
    }).toList();
  }

  /// Gemini `generateContent` reply: `{candidates:[{content:{parts:[{text}]}}]}`.
  List<Map<String, dynamic>> _peopleWire(Uri origin) {
    final out = <Map<String, dynamic>>[];
    for (final p in _users.listPeople()) {
      out.add(_personWith(p['id'] as String, p, origin));
    }
    return out;
  }

  Map<String, dynamic>? _personWire(String id, Uri origin) {
    final p = _users.getPerson(id);
    return p == null ? null : _personWith(id, p, origin);
  }

  Map<String, dynamic> _personWith(String id, Map<String, dynamic> base, Uri origin) {
    final samples = _voiceprints.speechSamples(id);
    final seconds = _voiceprints.speechSeconds(id);
    final learned = _voiceprints.voiceprint(id) != null;
    return {
      ...base,
      'speech_samples': [for (var i = 0; i < samples.length; i++) _sampleUrl(origin, id, i)],
      'speech_sample_transcripts': [
        for (final s in samples)
          _conversations
              .segments(s.conversationId)
              .where((seg) => seg.start >= s.start && seg.end <= s.end + 0.5)
              .map((seg) => seg.text)
              .join(' '),
      ],
      'talk_seconds': seconds,
      'voice_speech_seconds': seconds,
      'voice_needed_seconds': 30,
      'voice_learning_state': learned ? 'learned' : (seconds > 0 ? 'pending' : 'unknown'),
      'voice_readiness': learned ? 'learned' : 'unknown',
      'confidence_reasons': const <Object>[],
    };
  }

  static String _sampleUrl(Uri origin, String personId, int index) =>
      '${origin.replace(path: '', query: '', fragment: '')}'
      'v1/users/people/${Uri.encodeComponent(personId)}/speech-samples/$index';

  static Map<String, dynamic> _geminiContentReply(String text) => {
    'candidates': [
      {
        'content': {
          'parts': [
            {'text': text},
          ],
          'role': 'model',
        },
        'finishReason': 'STOP',
      },
    ],
  };

  /// Gemini `embedContent`/`batchEmbedContents` reply with a fixed 1024-dim
  /// Memory creation/edition helper: attach an on-device embedding vector
  /// when the local-embed engine is present so semantic search finds the
  /// memory later. Embedding failure never blocks the write.
  Future<Memory> _withEmbedding(Memory m) async {
    if (m.content.isEmpty) return m;
    try {
      final vectors = await _providers.embedSurface().embed([m.content]);
      if (vectors.length == 1) return _copyWithEmbedding(m, vectors.first);
    } catch (_) {}
    return m;
  }

  static Memory _copyWithEmbedding(Memory m, List<double> v) => Memory(
    id: m.id,
    content: m.content,
    category: m.category,
    createdAt: m.createdAt,
    sourceConversationId: m.sourceConversationId,
    embedding: v,
  );

  /// Memory search: semantic (embed query, cosine over stored vectors) when
  /// the on-device embedding surface is active; plain LIKE otherwise, and as
  /// fallback when no stored memory carries a vector.
  Future<List<Memory>> _searchMemoriesSmart(String query, {int limit = 10}) async {
    if (query.trim().isNotEmpty) {
      try {
        final vector = (await _providers.embedSurface().embed([query])).first;
        final hits = _knowledge.searchMemoriesVector(vector, limit: limit);
        if (hits != null) return hits;
      } catch (_) {
        // engine failed mid-flight — fall through to LIKE.
      }
    }
    return _knowledge.searchMemories(query, limit: limit);
  }

  /// zero vector — enough shape for the desktop's cosine code to run without a
  /// real embedding provider.
  static Map<String, dynamic> _embedReply(Map<String, dynamic> body) {
    const dim = 1024;
    final zero = List<double>.filled(dim, 0);
    if (body['requests'] is List) {
      final n = (body['requests'] as List).length;
      return {
        'embeddings': List.generate(n, (_) => {'values': zero}),
      };
    }
    return {
      'embedding': {'values': zero},
    };
  }

  /// Real-vector variant of [_embedReply]: one `values` per input text.
  static Map<String, dynamic> _embedReplyVectors(List<List<double>> vectors) {
    if (vectors.length == 1) {
      return {
        'embedding': {'values': vectors.first},
      };
    }
    return {
      'embeddings': [
        for (final v in vectors) {'values': v},
      ],
    };
  }

  /// Texts out of a Gemini `embedContent` / `batchEmbedContents` body.
  static List<String> _embedRequestTexts(Map<String, dynamic> body) {
    String? textOf(Object? request) {
      final content = request is Map ? request['content'] : null;
      final parts = content is Map ? content['parts'] : null;
      if (parts is List && parts.isNotEmpty) {
        final text = (parts.first as Map)['text'];
        if (text is String && text.isNotEmpty) return text;
      }
      // Some clients post `{'text': ...}` directly on the request.
      if (request is Map && request['text'] is String) return request['text'] as String;
      return null;
    }

    if (body['requests'] is List) {
      final out = <String>[];
      for (final r in body['requests'] as List) {
        final t = textOf(r);
        if (t != null) out.add(t);
      }
      return out;
    }
    final single = textOf(body);
    return single == null ? const [] : [single];
  }

  Future<Map<String, dynamic>> _body(Request req) async {
    final raw = await req.readAsString();
    if (raw.isEmpty) return <String, dynamic>{};
    final decoded = jsonDecode(raw);
    return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
  }
}

Response _json(Object? data, {int status = 200}) =>
    Response(status, body: jsonEncode(data), headers: {'content-type': 'application/json'});

final class _KeepAliveTick {
  const _KeepAliveTick();
}
