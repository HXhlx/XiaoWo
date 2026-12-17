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

  @override
  Future<LlmReply> complete(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async =>
      LlmReply(content: tokens.join(), model: model.id);

  @override
  Stream<String> stream(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async* {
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
