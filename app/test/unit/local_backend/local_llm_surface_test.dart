import 'package:flutter_test/flutter_test.dart';

import 'package:flutter_backend/embedded.dart';
import 'package:omi/local_backend/local_llm_backends.dart';
import 'package:omi/local_backend/local_llm_models.dart';
import 'package:omi/local_backend/local_llm_surface.dart';

/// A backend that records what it was asked and answers with fixed tokens.
class _FakeBackend implements LocalLlmBackend {
  _FakeBackend(this.model, this.tokens);

  final LocalLlmModel model;
  final List<String> tokens;
  int disposed = 0;

  /// The prompt the surface handed the engine.
  List<Map<String, String>>? lastMessages;

  @override
  Future<LlmReply> complete(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async {
    lastMessages = messages;
    return LlmReply(content: tokens.join(), model: model.id);
  }

  @override
  Stream<String> stream(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async* {
    lastMessages = messages;
    for (final t in tokens) {
      yield t;
    }
  }

  @override
  Future<void> dispose() async {
    disposed++;
  }
}

void main() {
  late List<LocalLlmModel> built;
  late List<_FakeBackend> backends;

  OnDeviceLlmSurface surfaceWith(List<String> tokens) {
    built = [];
    backends = [];
    return OnDeviceLlmSurface(
      backendFactory: (model) {
        built.add(model);
        final backend = _FakeBackend(model, tokens);
        backends.add(backend);
        return backend;
      },
    );
  }

  test('dispatches by model prefix and reports the model it ran', () async {
    final surface = surfaceWith(['hi']);

    final cactus = await surface.complete(
      [
        {'role': 'user', 'content': 'hello'},
      ],
      model: 'cactus-qwen3.5-0.8b-int4',
    );
    expect(cactus.model, 'cactus-qwen3.5-0.8b-int4');
    expect(built.single.engine, LocalLlmEngine.cactus);

    final edge = await surface.complete(
      [
        {'role': 'user', 'content': 'hello'},
      ],
      model: 'edge-llama-qwen3.5-2b-q4_k_m',
    );
    expect(edge.model, 'edge-llama-qwen3.5-2b-q4_k_m');
    expect(built.last.engine, LocalLlmEngine.edgeLlama);
  });

  test('an unknown or missing model id falls back to the default entry', () async {
    final surface = surfaceWith(['hi']);

    final unknown = await surface.complete(
      [
        {'role': 'user', 'content': 'hello'},
      ],
      model: 'qwen3-0.6b-q4_k_m',
    );
    expect(unknown.model, kLocalLlmModels.first.id);
    expect(built.single.id, kLocalLlmModels.first.id);

    final missing = await surface.complete([
      {'role': 'user', 'content': 'hello'},
    ]);
    expect(missing.model, kLocalLlmModels.first.id);
  });

  test('switching models disposes the backend it replaces', () async {
    final surface = surfaceWith(['hi']);

    await surface.complete(
      [
        {'role': 'user', 'content': 'hello'},
      ],
      model: 'cactus-qwen3.5-0.8b-int4',
    );
    final first = backends.single;
    expect(first.disposed, 0);

    await surface.complete(
      [
        {'role': 'user', 'content': 'hello'},
      ],
      model: 'edge-llama-qwen3.5-0.8b-q4_k_m',
    );
    expect(first.disposed, 1);
    expect(backends, hasLength(2));

    // The same model keeps its backend: no reload per request.
    await surface.complete(
      [
        {'role': 'user', 'content': 'hello'},
      ],
      model: 'edge-llama-qwen3.5-0.8b-q4_k_m',
    );
    expect(backends, hasLength(2));
    expect(backends.last.disposed, 0);
  });

  test('the reasoning block is stripped from a complete reply', () async {
    final surface = surfaceWith(['<think>reasoning</think>', 'answer']);

    final reply = await surface.complete(
      [
        {'role': 'user', 'content': 'hello'},
      ],
      model: 'cactus-qwen3.5-0.8b-int4',
    );
    expect(reply.content, 'answer');
  });

  test('the reasoning block is stripped from a streamed reply', () async {
    final surface = surfaceWith(['<think>rea', 'soning</think>', 'answer']);

    final tokens = await surface.stream(
      [
        {'role': 'user', 'content': 'hello'},
      ],
      model: 'cactus-qwen3.5-0.8b-int4',
    ).toList();
    expect(tokens.join(), 'answer');
  });

  group('prompt budget', () {
    /// A chat-shaped prompt: the system turn (persona + tool protocol),
    /// ten history turns and the current question.
    List<Map<String, String>> chatPrompt() => [
          {'role': 'system', 'content': 'S' * 4000},
          for (var i = 0; i < 10; i++) {'role': i.isEven ? 'user' : 'assistant', 'content': 'H$i ${'x' * 800}'},
          {'role': 'user', 'content': 'Q' * 200},
        ];

    test('the 0.8B tier trims the history and keeps the system prompt and the question', () async {
      final surface = surfaceWith(['hi']);
      final prompt = chatPrompt();

      await surface.complete(prompt, model: 'edge-llama-qwen3.5-0.8b-q4_k_m');

      final sent = backends.single.lastMessages!;
      expect(sent.length, lessThan(prompt.length));
      // The system turn and the current question are untouched.
      expect(sent.first['content'], prompt.first['content']);
      expect(sent.last['content'], prompt.last['content']);
      expect(sent.last['role'], 'user');
      // The history that stayed is the newest part of it.
      final keptHistory = sent.where((m) => m['content']!.startsWith('H')).toList();
      expect(keptHistory, isNotEmpty);
      expect(keptHistory.last['content'], prompt[10]['content']);
    });

    test('the 2B tier takes the same prompt without a trim', () async {
      final surface = surfaceWith(['hi']);
      final prompt = chatPrompt();

      await surface.complete(prompt, model: 'edge-llama-qwen3.5-2b-q4_k_m');

      expect(backends.single.lastMessages, prompt);
    });

    test('the streamed path is trimmed like the complete one', () async {
      final surface = surfaceWith(['hi']);
      final prompt = chatPrompt();

      await surface.stream(prompt, model: 'cactus-qwen3.5-0.8b-int4').toList();

      final sent = backends.single.lastMessages!;
      expect(sent.length, lessThan(prompt.length));
      expect(sent.first['content'], prompt.first['content']);
      expect(sent.last['content'], prompt.last['content']);
    });

    test('a prompt that fits is passed on unchanged', () async {
      final surface = surfaceWith(['hi']);
      final prompt = [
        {'role': 'system', 'content': '你是小蜗'},
        {'role': 'user', 'content': '你好'},
      ];

      await surface.complete(prompt, model: 'edge-llama-qwen3.5-0.8b-q4_k_m');

      expect(backends.single.lastMessages, prompt);
    });

    test('the vision path keeps its own conservative window', () {
      final surface = surfaceWith(['hi']);
      expect(surface.visionContextSize, 2048);
    });
  });

  test('disposing the surface disposes the loaded backend', () async {
    final surface = surfaceWith(['hi']);
    await surface.complete(
      [
        {'role': 'user', 'content': 'hello'},
      ],
      model: 'cactus-qwen3.5-0.8b-int4',
    );
    final backend = backends.single;

    await surface.dispose();
    expect(backend.disposed, 1);
  });
}
