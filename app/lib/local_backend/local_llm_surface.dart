import 'dart:io';

import 'package:flutter_backend/embedded.dart';
import 'package:llama_cpp_dart/llama_cpp_dart.dart';

import 'package:omi/local_backend/on_device_models.dart';

/// `local-llm` card, served by llama.cpp in-process (`llama_cpp_dart`).
///
/// The model is the on-demand downloader's `local-llm` artifact (Qwen3 0.6B
/// Q4_K_M GGUF, ~378MB) and the native side ships as the
/// `llama-cpp-dart.aar` in `android/app/libs` (loaded as `libllama.so`).
/// Every request maps the stateless [LlmSurface] contract onto a fresh
/// [EngineChat] — the worker isolate keeps one loaded model, the KV cache
/// cursor moves per session.
///
/// Qwen3 is a hybrid thinking model: replies may open with a `<think>…`
/// block. Both entry points strip it — the pipeline's strict-JSON prompts
/// must never see reasoning preambles.
class OnDeviceLlmSurface implements LlmSurface {
  OnDeviceLlmSurface({
    this.contextSize = 2048,
    this.libraryPath = 'libllama.so',
    this.maxTokens = 768,
  });

  /// BERT-era sizing: KV cache for 2048 tokens is ~26MB on 0.6B — the
  /// pipeline's prompts never come close.
  final int contextSize;

  /// The AAR's jniLibs soname; Android's dynamic loader resolves it from
  /// the APK.
  final String libraryPath;

  final int maxTokens;

  LlamaEngine? _engine;
  String? _loadedPath;

  /// The engine is reused across calls; a different model path (the user
  /// switched models on the card) reloads it.
  Future<LlamaEngine> _ensureEngine(String? model) async {
    if (!await isOnDeviceModelDownloaded('local-llm')) {
      throw LlmException(
          'on-device llm model not downloaded (请在供应商卡片里下载本地 LLM 模型)');
    }
    final root = await modelsRoot();
    final modelPath = await _findModelFile(root, model);
    final existing = _engine;
    if (existing != null && _loadedPath == modelPath) return existing;
    existing?.dispose();
    final engine = await LlamaEngine.spawn(
      libraryPath: libraryPath,
      // CPU-only: llama.cpp's mobile CUDA backend is not in this AAR.
      modelParams: ModelParams(path: modelPath, gpuLayers: 0),
      contextParams: ContextParams(nCtx: contextSize, nBatch: 512, nUbatch: 512),
    );
    _engine = engine;
    _loadedPath = modelPath;
    return engine;
  }

  /// The card's model id maps to `llm/<id>.gguf` under the models root —
  /// whichever model the user picked on the card is the one that loads. A
  /// second model (0.6B → 1.7B) only needs its catalog entry and download
  /// registration; nothing here changes.
  Future<String> _findModelFile(String root, String? model) async {
    final named = '$root/llm/${model ?? _defaultModel}.gguf';
    if (await File(named).exists()) return named;
    // The picker may name a model that was never downloaded: fall back to
    // the only gguf present (whatever the downloader fetched).
    final dir = Directory('$root/llm');
    if (await dir.exists()) {
      for (final f in await dir.list().toList()) {
        if (f is File && f.path.endsWith('.gguf') && await f.length() > 0) return f.path;
      }
    }
    throw LlmException('no gguf under $root/llm (重新下载本地 LLM 模型)');
  }

  /// Card id of the model the downloader registers; also the reply's
  /// reported model when the caller passed none.
  static const _defaultModel = 'qwen3-0.6b-q4_k_m';

  Future<EngineChat> _chatFor(List<Map<String, String>> messages, {String? model}) async {
    final engine = await _ensureEngine(model);
    final chat = await engine.createChat();
    for (final m in messages) {
      switch (m['role']) {
        case 'system':
          chat.addSystem(m['content'] ?? '');
        case 'assistant':
          chat.addAssistant(m['content'] ?? '');
        default:
          chat.addUser(m['content'] ?? '');
      }
    }
    return chat;
  }

  SamplerParams _sampler(double? temperature) =>
      SamplerParams(temperature: temperature ?? 0.7, topP: 0.9);

  @override
  Future<LlmReply> complete(List<Map<String, String>> messages,
      {String? model, double? temperature}) async {
    final chat = await _chatFor(messages, model: model);
    final buffer = StringBuffer();
    try {
      await for (final event in chat.generate(
        sampler: _sampler(temperature),
        maxTokens: maxTokens,
      )) {
        switch (event) {
          case TokenEvent():
            buffer.write(event.text);
          case DoneEvent():
            buffer.write(event.trailingText);
          case ShiftEvent():
            break;
        }
      }
    } on Exception catch (e) {
      throw LlmException('on-device llm: $e');
    }
    return LlmReply(content: stripThink(buffer.toString()), model: model ?? _defaultModel);
  }

  @override
  Stream<String> stream(List<Map<String, String>> messages,
      {String? model, double? temperature}) async* {
    final chat = await _chatFor(messages, model: model);
    final raw = chat.generate(sampler: _sampler(temperature), maxTokens: maxTokens)
        .map((event) => switch (event) {
              TokenEvent() => event.text,
              DoneEvent() => event.trailingText,
              ShiftEvent() => '',
            })
        .where((t) => t.isNotEmpty);
    yield* stripThinkStream(raw);
  }

  void dispose() {
    _engine?.dispose();
    _engine = null;
    _loadedPath = null;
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
