/// The two inference runtimes behind the `local-llm` card.
///
/// Each backend owns one loaded model and answers the stateless [LlmSurface]
/// calls on top of it. The surface picks the backend by the model id's prefix,
/// so the card's dropdown decides the engine — there is no engine setting of
/// its own.
library;

import 'package:cactus/models/types.dart';
// The FFI layer of `package:cactus` lives under `src/`: it is the only part
// of the package that talks to the native library without the Supabase
// telemetry that `CactusLM` would pull in.
// ignore: implementation_imports
import 'package:cactus/src/services/context.dart';
import 'package:flutter_backend/embedded.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';

import 'local_llm_models.dart';

/// One loaded engine.
abstract class LocalLlmBackend {
  Future<LlmReply> complete(
    List<Map<String, String>> messages, {
    double? temperature,
  });

  Stream<String> stream(
    List<Map<String, String>> messages, {
    double? temperature,
  });

  Future<void> dispose();
}

/// Builds the backend that runs [model].
///
/// [contextSize] defaults to the model's own tier ([LocalLlmModel.contextSize]):
/// the window the registry was sized for, not a constant of the backend. The
/// two engines must be initialized with the same window the prompt budget
/// assumes, or the engine refuses prompts the budget called safe.
LocalLlmBackend createLocalLlmBackend(
  LocalLlmModel model, {
  int? contextSize,
  int maxTokens = 768,
}) {
  final window = contextSize ?? model.contextSize;
  return switch (model.engine) {
    LocalLlmEngine.edgeLlama => EdgeLlmBackend(model, contextSize: window, maxTokens: maxTokens),
    LocalLlmEngine.cactus => CactusLlmBackend(model, contextSize: window, maxTokens: maxTokens),
  };
}

const _notDownloaded = 'on-device llm model not downloaded (请在供应商卡片里下载本地 LLM 模型)';

/// Edge AI (`flutter_edge_ai` + `flutter_edge_ai_llama`), GGUF on
/// llama.cpp.
///
/// The model file lives in Edge AI's own store; this backend only activates
/// it and talks to it. Qwen3.5 switches thinking through the template's
/// `enable_thinking` argument, so the chat is opened with thinking off —
/// the reply must not start with a reasoning block.
class EdgeLlmBackend implements LocalLlmBackend {
  EdgeLlmBackend(
    this.model, {
    int? contextSize,
    this.maxTokens = 768,
  }) : contextSize = contextSize ?? model.contextSize;

  final LocalLlmModel model;

  /// The llama.cpp context window (`n_ctx`): the KV-cache budget the prompt
  /// and the reply share.
  final int contextSize;

  /// The reply cap. The window itself is [contextSize] — Edge AI's
  /// `maxTokens` parameter *is* the context window, not the reply length, so
  /// the two must not be confused.
  final int maxTokens;

  InferenceModel? _loaded;

  Future<InferenceModel> _ensureModel() async {
    final existing = _loaded;
    if (existing != null) return existing;
    await ensureEdgeLlmInitialized();
    if (!await FlutterEdgeAi.isModelInstalled(model.slug)) {
      throw LlmException(_notDownloaded);
    }
    await _activate();
    // Edge AI's `maxTokens` is the CONTEXT WINDOW (input + output), so the
    // window the registry sized for is what the engine is opened with. The
    // reply cap is passed per chat (`maxOutputTokens`).
    final loaded = await FlutterEdgeAi.getActiveModel(maxTokens: contextSize);
    _loaded = loaded;
    return loaded;
  }

  /// `install()` is idempotent when the source matches: it activates an
  /// already-installed file without downloading it. The recorded source is
  /// used, so a mirror fallback at download time does not turn a model switch
  /// into a re-download.
  Future<void> _activate() async {
    final wanted = model.slug.split('.').first;
    if (FlutterEdgeAi.activeModelSpec?.name == wanted) return;
    final url = await edgeLlmSource(model);
    await FlutterEdgeAi.installModel(
      modelType: ModelType.qwen35,
      fileType: ModelFileType.gguf,
    ).fromNetwork(url, filename: model.slug, expectedSize: model.sizeBytes).install();
  }

  ({String? system, List<Message> turns}) _prepare(
    List<Map<String, String>> messages,
  ) {
    final systems = <String>[];
    final turns = <Message>[];
    for (final m in messages) {
      final role = m['role'] ?? 'user';
      final content = m['content'] ?? '';
      if (role == 'system') {
        if (content.isNotEmpty) systems.add(content);
      } else {
        turns.add(Message.text(text: content, isUser: role != 'assistant'));
      }
    }
    return (
      system: systems.isEmpty ? null : systems.join('\n\n'),
      turns: turns,
    );
  }

  Future<InferenceChat> _openChat(
    List<Map<String, String>> messages,
    double? temperature,
  ) async {
    final loaded = await _ensureModel();
    final prepared = _prepare(messages);
    final chat = await loaded.openChat(
      temperature: temperature ?? 0.7,
      maxOutputTokens: maxTokens,
      enableThinking: false,
      systemInstruction: prepared.system,
    );
    for (final turn in prepared.turns) {
      await chat.addQuery(turn);
    }
    return chat;
  }

  @override
  Future<LlmReply> complete(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async {
    try {
      final chat = await _openChat(messages, temperature);
      try {
        final response = await chat.generateChatResponse();
        final text = response is TextResponse ? response.token : '';
        return LlmReply(content: text, model: model.id);
      } finally {
        await chat.close();
      }
    } on LlmException {
      rethrow;
    } catch (e) {
      throw LlmException('on-device llm: $e');
    }
  }

  @override
  Stream<String> stream(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async* {
    InferenceChat? chat;
    try {
      chat = await _openChat(messages, temperature);
      await for (final event in chat.generateChatResponseAsync()) {
        if (event is TextResponse && event.token.isNotEmpty) {
          yield event.token;
        }
      }
    } on LlmException {
      rethrow;
    } catch (e) {
      throw LlmException('on-device llm: $e');
    } finally {
      await chat?.close();
    }
  }

  @override
  Future<void> dispose() async {
    final loaded = _loaded;
    _loaded = null;
    if (loaded != null) {
      try {
        await loaded.close();
      } catch (_) {
        // The native side may already be gone; dropping the reference is fine.
      }
    }
  }
}

/// Cactus' int4 weights.
///
/// Only `CactusContext` (FFI + isolate) is used: `CactusLM` fetches a
/// quantization value from Supabase on every call and initializes telemetry
/// unconditionally, which this offline-first app cannot accept. Importing the
/// private `src/` path is the price; `cactus` is pinned to 1.3.0.
class CactusLlmBackend implements LocalLlmBackend {
  CactusLlmBackend(
    this.model, {
    int? contextSize,
    this.maxTokens = 768,
    Future<(int?, String)> Function(String modelPath, int contextSize)? initContext,
  })  : contextSize = contextSize ?? model.contextSize,
        _initContext = initContext ?? CactusContext.initContext;

  final LocalLlmModel model;

  final Future<(int?, String)> Function(String modelPath, int contextSize) _initContext;

  /// The window the Cactus context is initialized with — the KV-cache budget
  /// the prompt and the reply share.
  final int contextSize;

  /// The reply cap (Cactus' `maxTokens`).
  final int maxTokens;

  /// The cactus 1.3.0 quantization argument only sizes the response buffer (32 = 24 KiB at 768 tokens).
  static const responseBufferMultiplier = 32;

  int? _handle;

  Future<int> _ensureHandle() async {
    final existing = _handle;
    if (existing != null) return existing;
    if (!await isLocalLlmModelDownloaded(model.id)) {
      throw LlmException(_notDownloaded);
    }
    final dir = await cactusModelDir(model.slug);
    final (handle, _) = await _initContext(dir.path, contextSize);
    if (handle == null) {
      // An init failure does not mean the downloaded files are corrupt.
      throw LlmException('on-device llm init failed');
    }
    _handle = handle;
    return handle;
  }

  List<ChatMessage> _messages(List<Map<String, String>> messages) => [
        for (final m in messages)
          ChatMessage(
            content: m['content'] ?? '',
            role: switch (m['role']) {
              'assistant' => 'assistant',
              'system' => 'system',
              _ => 'user',
            },
          ),
      ];

  CactusCompletionParams _params(double? temperature) => CactusCompletionParams(
        model: model.slug,
        temperature: temperature,
        maxTokens: maxTokens,
      );

  @override
  Future<LlmReply> complete(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async {
    try {
      final handle = await _ensureHandle();
      final result = await CactusContext.completion(
        handle,
        _messages(messages),
        _params(temperature),
        responseBufferMultiplier,
      );
      if (!result.success) {
        throw LlmException('on-device llm: ${result.response}');
      }
      return LlmReply(content: result.response, model: model.id);
    } on LlmException {
      rethrow;
    } catch (e) {
      throw LlmException('on-device llm: $e');
    }
  }

  @override
  Stream<String> stream(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async* {
    try {
      final handle = await _ensureHandle();
      yield* CactusContext.completionStream(
        handle,
        _messages(messages),
        _params(temperature),
        responseBufferMultiplier,
      ).stream;
    } on LlmException {
      rethrow;
    } catch (e) {
      throw LlmException('on-device llm: $e');
    }
  }

  @override
  Future<void> dispose() async {
    final handle = _handle;
    _handle = null;
    if (handle != null) CactusContext.freeContext(handle);
  }
}
