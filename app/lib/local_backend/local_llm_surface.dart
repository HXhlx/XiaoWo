import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_backend/embedded.dart';
import 'package:llamadart/llamadart.dart';

import 'package:omi/local_backend/local_llm_backends.dart';
import 'package:omi/local_backend/local_llm_budget.dart';
import 'package:omi/local_backend/local_llm_models.dart';
import 'package:omi/local_backend/on_device_models.dart';

/// `local-llm` card, served in-process by one of two engines.
///
/// The card's dropdown names the model, and the model's id prefix names the
/// engine: `edge-llama-` runs the GGUF on Edge AI's llama.cpp backend,
/// `cactus-` runs Cactus' own int4 weights. The surface is a router over
/// those two backends — it holds the loaded engine, swaps it when the user
/// picks another model, and reports the model it actually used.
///
/// Every reply leaves through one of the three text paths — [complete],
/// [stream] and [describeImage] — and all three strip the reasoning block a
/// Qwen-family model may open with. The pipeline's strict-JSON prompts must
/// never see reasoning preambles.
///
/// The text path runs with the window the registry sized for the model
/// ([LocalLlmModel.contextSize]: 4096 for the 0.8B weights, 8192 for the
/// 2B ones), and every prompt is trimmed to what that window can take before
/// it reaches the engine — see [LlmPromptBudget]. The vision path keeps its
/// own conservative window ([visionContextSize]).
class OnDeviceLlmSurface implements LlmSurface {
  OnDeviceLlmSurface({
    this.visionContextSize = 2048,
    this.maxTokens = 768,
    LocalLlmBackend Function(LocalLlmModel model)? backendFactory,
  }) {
    // The text path takes its window from the model's tier (the registry's
    // `contextSize`), not from a constant here: the engine and the prompt
    // budget must agree on the window.
    _backendFactory = backendFactory ??
        (model) => createLocalLlmBackend(
              model,
              maxTokens: maxTokens,
            );
  }

  /// The window the *vision* tower runs with.
  ///
  /// A photo burst asks for many frames, so the vision path keeps the
  /// conservative sizing it has always had; only the text path is tiered.
  final int visionContextSize;

  /// The reply cap, in tokens. The prompt budget reserves it before the
  /// prompt gets a share of the window.
  final int maxTokens;

  late final LocalLlmBackend Function(LocalLlmModel model) _backendFactory;

  LocalLlmBackend? _backend;
  String? _backendModelId;

  /// The vision tower's own engine. A photo burst asks for many frames, so
  /// the weights stay loaded until the model path changes.
  LlamaEngine? _visionEngine;
  String? _visionPath;

  /// The loaded engine for the current model. Switching models disposes the
  /// old one first — two llama.cpp contexts at once would double the
  /// resident weights.
  Future<LocalLlmBackend> _backendFor(LocalLlmModel model) async {
    final existing = _backend;
    if (existing != null && _backendModelId == model.id) return existing;
    await existing?.dispose();
    _backend = null;
    _backendModelId = null;
    final created = _backendFactory(model);
    _backend = created;
    _backendModelId = model.id;
    return created;
  }

  @override
  Future<LlmReply> complete(
    List<Map<String, String>> messages, {
    String? model,
    double? temperature,
  }) async {
    // An unknown or missing model id falls back to the default entry; the
    // reply reports the model that actually ran.
    final resolved = localLlmModelOrFallback(model);
    final fit = _fit(resolved, messages);
    final backend = await _backendFor(resolved);
    final reply = await backend.complete(fit.messages, temperature: temperature);
    return LlmReply(content: stripThink(reply.content), model: resolved.id);
  }

  @override
  Stream<String> stream(
    List<Map<String, String>> messages, {
    String? model,
    double? temperature,
  }) async* {
    final resolved = localLlmModelOrFallback(model);
    final fit = _fit(resolved, messages);
    final backend = await _backendFor(resolved);
    yield* stripThinkStream(
      backend.stream(fit.messages, temperature: temperature),
    );
  }

  /// Trims [messages] to what the model's window can take.
  ///
  /// The window is the model's tier, so the budget follows the weights the
  /// user picked. The trim keeps the system prompt and the current question
  /// and drops the oldest history first; a trim is logged without any
  /// message content, so a real-device logcat shows how much was cut
  /// without leaking what was said.
  LlmPromptFit _fit(LocalLlmModel resolved, List<Map<String, String>> messages) {
    final budget = LlmPromptBudget(contextSize: resolved.contextSize, maxTokens: maxTokens);
    final fit = budget.fit(messages);
    if (fit.droppedMessages > 0 || fit.overBudget) {
      debugPrint(
        '[local-llm] budget model=${resolved.id} context=${resolved.contextSize} '
        'dropped=${fit.droppedMessages} est_tokens=${fit.estimatedTokens} '
        'usable=${fit.usableTokens} over_budget=${fit.overBudget}',
      );
    }
    return fit;
  }

  /// Scene describe for a [ModelProfile] multimodal id.
  ///
  /// Needs the GGUF and a sibling `mmproj` file. The vision tower is loaded
  /// through llamadart, the same llama.cpp runtime the Edge engine uses, but
  /// as its own handle: the card's text model and the vision tower do not
  /// have to be the same file.
  ///
  /// [prompt] is the caller's ([scenePrompt] for a single photo,
  /// [sheetPrompt] for a batched contact sheet); the sheet's cells fit the
  /// same [maxTokens] clamp because each photo is downscaled to a cell first.
  Future<String> describeImage(
    String modelId,
    Uint8List jpeg,
    String prompt,
  ) async {
    final root = await modelsRoot();
    final modelPath = await _firstExisting([
      '$root/vlm/$modelId.gguf',
      '$root/llm/$modelId.gguf',
    ]);
    final mmprojPath = await _firstExisting([
      '$root/vlm/$modelId.mmproj.gguf',
      '$root/llm/$modelId.mmproj.gguf',
    ]);
    if (modelPath == null || mmprojPath == null) {
      throw LlmException('local vision weights missing for $modelId');
    }
    final engine = await _visionEngineFor(modelPath, mmprojPath);
    try {
      final session = ChatSession(engine, maxContextTokens: visionContextSize);
      final buffer = StringBuffer();
      await for (final text in session.create(
        [
          LlamaTextContent(prompt),
          LlamaImageContent(bytes: jpeg),
        ],
        enableThinking: false,
      ).textDeltas()) {
        buffer.write(text);
      }
      return stripThink(buffer.toString()).trim();
    } on Exception catch (e) {
      throw LlmException('on-device vision: $e');
    }
  }

  /// The loaded vision engine for [modelPath]. A different model path
  /// reloads the weights; the same one is reused across frames.
  Future<LlamaEngine> _visionEngineFor(
    String modelPath,
    String mmprojPath,
  ) async {
    final existing = _visionEngine;
    if (existing != null && _visionPath == modelPath) return existing;
    existing?.dispose();
    final engine = LlamaEngine(LlamaBackend());
    try {
      await engine.setModel(
        LlamaModel(
          ModelSource.path(modelPath),
          projector: ModelSource.path(mmprojPath),
        ),
        params: ModelParams(contextSize: visionContextSize),
      );
    } catch (_) {
      await engine.dispose();
      rethrow;
    }
    _visionEngine = engine;
    _visionPath = modelPath;
    return engine;
  }

  Future<void> dispose() async {
    final backend = _backend;
    _backend = null;
    _backendModelId = null;
    await backend?.dispose();
    final vision = _visionEngine;
    _visionEngine = null;
    _visionPath = null;
    await vision?.dispose();
  }
}

/// Strips a leading `<think>…</think>` block from a complete reply.
String stripThink(String text) {
  final open = text.indexOf('<think>');
  if (open < 0) return text;
  final close = text.indexOf('</think>', open);
  if (close < 0) return text.substring(open + '<think>'.length); // unterminated: thinking only
  return text.replaceRange(open, close + '</think>'.length, '');
}

/// Streaming counterpart: a small state machine that holds back bytes until
/// it can tell whether the reply opens with a thinking block, drops the
/// block's content, and then passes everything through.
Stream<String> stripThinkStream(Stream<String> tokens) async* {
  // 0 = deciding (buffering a possible '<think>' prefix), 1 = inside think.
  var mode = 0;
  var buf = '';
  const open = '<think>';
  const close = '</think>';
  await for (final t in tokens) {
    if (mode == 0) {
      buf += t;
      final at = buf.indexOf(open);
      if (at >= 0) {
        buf = buf.substring(at + open.length);
        final end = buf.indexOf(close);
        if (end >= 0) {
          yield buf.substring(end + close.length);
          buf = '';
          mode = 0; // back to deciding: a second think block is possible
        } else {
          mode = 1;
        }
        continue;
      }
      // Not opening a think block once the prefix can't match — flush.
      if (buf.length >= open.length) {
        yield buf;
        buf = '';
      } else if (!open.startsWith(buf)) {
        yield buf;
        buf = '';
      }
      continue;
    }
    if (mode == 1) {
      buf += t;
      final end = buf.indexOf(close);
      if (end >= 0) {
        yield buf.substring(end + close.length);
        buf = '';
        mode = 0;
      }
    }
  }
  if (buf.isNotEmpty) yield buf;
}

Future<String?> _firstExisting(List<String> paths) async {
  for (final path in paths) {
    final file = File(path);
    if (await file.exists() && await file.length() > 0) return path;
  }
  return null;
}
