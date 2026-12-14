import 'package:http/http.dart' as http;
import 'package:openai_dart/openai_dart.dart' as openai;

import 'provider_surfaces.dart';

const kDefaultLlmUpstream = 'http://127.0.0.1:4000/v1';

/// OpenAI-compatible chat client pointed at the local gateway (LiteLLM
/// `:4000/v1` in the harness; deepseek-flash is the model behind it).
/// Serves both desktop `/v2/chat/completions` (non-stream) and mobile
/// `/v2/messages` (SSE stream) — request framing and SSE parsing live in
/// package:openai_dart.
class LlmClient implements LlmSurface {
  LlmClient({
    http.Client? client,
    this.upstream = kDefaultLlmUpstream,
    this.apiKey,
    this.defaultModel = 'deepseek-flash',
  }) : _borrowedHttp = client,
       _openai = openai.OpenAIClient(
         config: openai.OpenAIConfig(
           baseUrl: upstream,
           authProvider: apiKey == null ? null : openai.ApiKeyProvider(apiKey),
         ),
         // Owned when null: OpenAIClient closes what it created.
         httpClient: client,
       );

  final String upstream;
  final String? apiKey;
  final String defaultModel;

  /// A caller-supplied [http.Client] this client must close (mirrors the
  /// pre-SDK contract: `close()` always closed the injected client).
  final http.Client? _borrowedHttp;
  final openai.OpenAIClient _openai;

  List<openai.ChatMessage> _messages(List<Map<String, String>> messages) => [
    for (final m in messages)
      switch (m['role']) {
        'system' => openai.ChatMessage.system(m['content'] ?? ''),
        'assistant' => openai.ChatMessage.assistant(content: m['content']),
        _ => openai.ChatMessage.user(m['content'] ?? ''),
      },
  ];

  openai.ChatCompletionCreateRequest _request(String? model, List<Map<String, String>> messages, double? temperature) =>
      openai.ChatCompletionCreateRequest(
        model: model ?? defaultModel,
        messages: _messages(messages),
        temperature: temperature,
      );

  /// Non-streaming completion. Returns assistant text ('' when the provider
  /// returns no choices — the desktop tolerates that as empty_answer).
  @override
  Future<LlmReply> complete(List<Map<String, String>> messages, {String? model, double? temperature}) async {
    // D-B13-3 (M10): one logcat line per provider call so B14 can count
    // requests. Printed via `print` (lands on the flutter logcat tag, like the
    // shelf request logger); it names no message content and no key.
    final start = DateTime.now();
    final callModel = model ?? defaultModel;
    try {
      final res = await _openai.chat.completions.create(_request(model, messages, temperature));
      final content = res.choices.isEmpty ? '' : (res.choices.first.message.content ?? '');
      final ms = DateTime.now().difference(start).inMilliseconds;
      print('[llm-call] route=chat provider=$upstream model=$callModel ms=$ms result=ok');
      return LlmReply(content: content, model: res.model);
    } on openai.OpenAIException catch (e) {
      final ms = DateTime.now().difference(start).inMilliseconds;
      print('[llm-call] route=chat provider=$upstream model=$callModel ms=$ms result=error');
      throw LlmException('upstream: $e');
    }
  }

  /// Streaming completion yielding content deltas as they arrive.
  @override
  Stream<String> stream(List<Map<String, String>> messages, {String? model, double? temperature}) async* {
    try {
      yield* _openai.chat.completions.createStream(_request(model, messages, temperature)).textDeltas();
    } on openai.OpenAIException catch (e) {
      throw LlmException('upstream stream: $e');
    }
  }

  void close() {
    _openai.close();
    _borrowedHttp?.close();
  }
}

class LlmReply {
  LlmReply({required this.content, this.model});
  final String content;
  final String? model;
}

class LlmException implements Exception {
  LlmException(this.message, {this.noRoute = false});
  final String message;

  /// True when no channel is configured for the capability at all (an empty
  /// route chain), as opposed to a configured channel failing mid-call. The
  /// chat SSE layer turns this into an actionable "activate a provider" error
  /// code instead of a generic server error.
  final bool noRoute;

  @override
  String toString() => 'LlmException: $message';
}
