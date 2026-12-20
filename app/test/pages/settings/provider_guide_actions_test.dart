import 'dart:async';
import 'dart:convert';

import 'package:flutter_edge_ai/flutter_edge_ai.dart' show CancelToken;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:omi/backend/http/api/provider_settings.dart' as api;
import 'package:omi/local_backend/local_llm_models.dart' as llm;
import 'package:omi/local_backend/model_bootstrap.dart';
import 'package:omi/pages/settings/provider_guide_actions.dart';

const _localModel = 'cactus-qwen3.5-0.8b-int4';
const _otherLocalModel = 'edge-llama-qwen3.5-2b-q4_k_m';

api.ProviderChannel _channel(
  String id,
  String label, {
  List<String> capabilities = const [],
  bool requiresKey = true,
  bool requiresModel = false,
  String defaultVoice = '',
}) =>
    api.ProviderChannel(
      id: id,
      label: label,
      capabilities: capabilities,
      requiresKey: requiresKey,
      requiresModel: requiresModel,
      defaultVoice: defaultVoice,
    );

class _FakeBackend {
  _FakeBackend(this.settings);

  api.ProviderSettings settings;
  final List<Map<String, dynamic>> savedBodies = [];
  final List<Map<String, dynamic>> modelBodies = [];
  final List<Map<String, dynamic>> keyBodies = [];
  bool failSave = false;
  bool failReport = false;
  bool keyActivated = true;

  late final api.ProviderApi client = api.ProviderApi(send: (method, path, body) async {
    if (method == 'PUT' && path == 'v1/provider/settings') {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      savedBodies.add(decoded);
      if (failSave) return http.Response('nope', 500);
      settings = api.ProviderSettings.fromJson(decoded);
      return _json(decoded);
    }
    if (method == 'PUT' && path == 'v1/provider/model') {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      modelBodies.add(decoded);
      if (failReport) return http.Response('nope', 500);
      return _json({'status': 'ok', 'activated': true});
    }
    if (method == 'PUT' && path == 'v1/provider/key') {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      keyBodies.add(decoded);
      return _json({'status': 'ok', 'activated': keyActivated});
    }
    return http.Response('unexpected $method $path', 404);
  });

  static http.Response _json(Object body) => http.Response.bytes(
        utf8.encode(jsonEncode(body)),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
}

class _FakeModels {
  final Set<String> ready = {};
  final List<String> downloads = [];
  bool failDownload = false;

  ModelBootstrap get bootstrap => ModelBootstrap(
        ready: (id, model) async => ready.contains('$id:${model ?? ''}'),
        download: (id, model, onProgress) async {
          final key = '$id:${model ?? ''}';
          downloads.add(key);
          onProgress(0.5);
          if (failDownload) throw StateError('download failed');
          ready.add(key);
          return 100;
        },
      );
}

void main() {
  test('promoteRoute keeps the old primary and dedupes fallbacks', () {
    final chain = promoteRoute(
      const api.RouteChain(primary: 'modelscope', fallbacks: ['siliconflow', 'modelscope', 'local-llm', 'siliconflow']),
      'local-llm',
    );
    expect(chain.primary, 'local-llm');
    expect(chain.fallbacks, ['modelscope', 'siliconflow']);
  });

  test('withLlmRouteAndModel preserves unrelated fields and clears on empty', () {
    const settings = api.ProviderSettings(
      version: 3,
      accounts: [
        api.ProviderAccount(
          id: 'minimax',
          baseUrl: 'https://example.invalid',
          endpointOverrides: {'tts': 'https://tts.invalid'},
          selectedModels: {'asr': 'asr-1.0', 'llm': 'MiniMax-old'},
          capabilities: {'asr', 'llm'},
          defaultVoice: 'voice',
        ),
        api.ProviderAccount(
          id: 'local-llm',
          selectedModels: {'llm': _otherLocalModel},
          discoveredModels: {
            'llm': ['x']
          },
        ),
      ],
      routing: {
        'asr': api.RouteChain(primary: 'local-sensevoice', fallbacks: ['local-whisper']),
        'llm': api.RouteChain(primary: 'modelscope', fallbacks: ['siliconflow', 'minimax']),
      },
    );
    final next = withLlmRouteAndModel(settings, channelId: 'minimax', selectedModel: '');
    final minimax = next.account('minimax')!;
    expect(minimax.baseUrl, 'https://example.invalid');
    expect(minimax.endpointOverrides, {'tts': 'https://tts.invalid'});
    expect(minimax.selectedModels['asr'], 'asr-1.0');
    expect(minimax.selectedModels.containsKey('llm'), isFalse, reason: 'empty restores the default model');
    expect(minimax.capabilities, {'asr', 'llm'});
    expect(minimax.defaultVoice, 'voice');
    expect(next.account('local-llm')!.selectedModels['llm'], _otherLocalModel);
    expect(next.routing['asr']!.primary, 'local-sensevoice');
    expect(next.routing['llm']!.primary, 'minimax');
    expect(next.routing['llm']!.fallbacks, ['modelscope', 'siliconflow']);
  });

  test('enableCloudLlm stores key outside settings and saves route once', () async {
    final backend = _FakeBackend(const api.ProviderSettings(
      version: 1,
      accounts: [
        api.ProviderAccount(
          id: 'minimax',
          baseUrl: 'https://api.example',
          endpointOverrides: {'llm': 'https://llm.example'},
          selectedModels: {'asr': 'asr-1.0'},
          capabilities: {'asr', 'llm'},
        ),
        api.ProviderAccount(id: 'other', selectedModels: {'llm': 'keep'}),
      ],
      routing: {
        'tts': api.RouteChain(primary: 'local-tts'),
        'llm': api.RouteChain(primary: 'modelscope', fallbacks: ['minimax', 'siliconflow']),
      },
    ));
    final saved = await enableCloudLlm(
      client: backend.client,
      settings: backend.settings,
      catalog: [
        _channel('minimax', 'MiniMax', capabilities: ['asr', 'llm']),
      ],
      activeLlmIds: const [],
      providerId: 'minimax',
      key: '  secret-key  ',
      modelId: 'MiniMax-M3',
    );
    expect(backend.keyBodies, [
      {'id': 'minimax', 'key': 'secret-key'}
    ]);
    expect(backend.savedBodies, hasLength(1), reason: 'one settings write');
    expect(backend.savedBodies.single.toString().contains('secret-key'), isFalse);
    final account = saved.account('minimax')!;
    expect(account.baseUrl, 'https://api.example');
    expect(account.endpointOverrides, {'llm': 'https://llm.example'});
    expect(account.selectedModels['asr'], 'asr-1.0');
    expect(account.selectedModels['llm'], 'MiniMax-M3');
    expect(saved.account('other')!.selectedModels['llm'], 'keep');
    expect(saved.routing['tts']!.primary, 'local-tts');
    expect(saved.routing['llm']!.primary, 'minimax');
    expect(saved.routing['llm']!.fallbacks, ['modelscope', 'siliconflow']);
  });

  test('enableCloudLlm reuses an active provider and clears a pinned model', () async {
    final backend = _FakeBackend(const api.ProviderSettings(
      version: 1,
      accounts: [
        api.ProviderAccount(
          id: 'modelscope',
          selectedModels: {'llm': 'old-pinned'},
          capabilities: {'llm'},
        ),
      ],
      routing: {
        'llm': api.RouteChain(primary: '', fallbacks: []),
      },
    ));
    final saved = await enableCloudLlm(
      client: backend.client,
      settings: backend.settings,
      catalog: [
        _channel('modelscope', 'ModelScope', capabilities: ['llm']),
      ],
      activeLlmIds: const ['modelscope'],
      providerId: 'modelscope',
      key: '',
      modelId: '',
    );
    expect(backend.keyBodies, isEmpty);
    expect(backend.savedBodies, hasLength(1));
    expect(saved.account('modelscope')!.selectedModels.containsKey('llm'), isFalse);
    expect(saved.routing['llm']!.primary, 'modelscope');

    final ignored = _FakeBackend(backend.settings);
    await expectLater(
      enableCloudLlm(
        client: ignored.client,
        settings: ignored.settings,
        catalog: [
          _channel('modelscope', 'ModelScope', capabilities: ['llm']),
        ],
        activeLlmIds: const [],
        providerId: 'modelscope',
        key: '',
        modelId: '',
      ),
      throwsA(isA<StateError>()),
    );
    expect(ignored.keyBodies, isEmpty);
    expect(ignored.savedBodies, isEmpty);
  });

  test('enableCloudLlm never probes local, unknown or non-llm providers', () async {
    final backend = _FakeBackend(const api.ProviderSettings(
      version: 1,
      accounts: [
        api.ProviderAccount(id: 'custom', capabilities: {'asr'}),
        api.ProviderAccount(id: 'custom-llm', capabilities: {'llm'}),
      ],
      routing: {},
    ));
    for (final id in ['local-llm', 'unknown', 'minimax-tts', 'custom']) {
      await expectLater(
        enableCloudLlm(
          client: backend.client,
          settings: backend.settings,
          catalog: [
            _channel('minimax-tts', 'TTS', capabilities: ['tts']),
          ],
          activeLlmIds: const [],
          providerId: id,
          key: 'would-probe',
          modelId: '',
        ),
        throwsA(isA<StateError>()),
        reason: '$id must be rejected before setKey',
      );
    }
    expect(backend.keyBodies, isEmpty);
    expect(backend.savedBodies, isEmpty);

    // A saved custom account that really supports llm is allowed without a key
    // when it is already active.
    final saved = await enableCloudLlm(
      client: backend.client,
      settings: backend.settings,
      catalog: [],
      activeLlmIds: const ['custom-llm'],
      providerId: 'custom-llm',
      key: '',
      modelId: '',
    );
    expect(saved.routing['llm']!.primary, 'custom-llm');
  });

  test('enableCloudLlm fails without writing when key or save fails', () async {
    final backend = _FakeBackend(const api.ProviderSettings(
      version: 1,
      accounts: [],
      routing: {},
    ));
    backend.keyActivated = false;
    await expectLater(
      enableCloudLlm(
        client: backend.client,
        settings: backend.settings,
        catalog: [
          _channel('minimax', 'MiniMax', capabilities: ['llm']),
        ],
        activeLlmIds: const [],
        providerId: 'minimax',
        key: 'k',
        modelId: '',
      ),
      throwsA(isA<StateError>()),
    );
    expect(backend.savedBodies, isEmpty);

    backend.keyActivated = true;
    backend.failSave = true;
    await expectLater(
      enableCloudLlm(
        client: backend.client,
        settings: backend.settings,
        catalog: [
          _channel('minimax', 'MiniMax', capabilities: ['llm']),
        ],
        activeLlmIds: const [],
        providerId: 'minimax',
        key: 'k',
        modelId: '',
      ),
      throwsA(isA<api.ProviderApiException>()),
    );
    expect(backend.settings.routing['llm'], isNull, reason: 'route is only switched by a saved document');
  });

  test('enableLocalLlm downloads only the exact model then saves once', () async {
    final backend = _FakeBackend(const api.ProviderSettings(
      version: 1,
      accounts: [
        api.ProviderAccount(id: 'local-llm', selectedModels: {'llm': _otherLocalModel}),
      ],
      routing: {
        'llm': api.RouteChain(primary: 'modelscope', fallbacks: ['siliconflow', 'local-llm']),
      },
    ));
    final models = _FakeModels();
    final progress = <double>[];
    final saved = await enableLocalLlm(
      client: backend.client,
      settings: backend.settings,
      catalog: [
        _channel('local-llm', 'Local LLM', capabilities: ['llm'], requiresKey: false, requiresModel: true),
      ],
      modelId: _localModel,
      bootstrap: models.bootstrap,
      onProgress: progress.add,
    );
    expect(models.downloads, ['local-llm:$_localModel']);
    expect(backend.modelBodies, [
      {'id': 'local-llm', 'sizeBytes': 100, 'model': _localModel}
    ]);
    expect(backend.savedBodies, hasLength(1));
    expect(progress, [0.5, 1.0]);
    expect(saved.account('local-llm')!.selectedModels['llm'], _localModel);
    expect(saved.routing['llm']!.primary, 'local-llm');
    expect(saved.routing['llm']!.fallbacks, ['modelscope', 'siliconflow']);
  });

  test('enableLocalLlm does not switch the route when download fails', () async {
    final backend = _FakeBackend(const api.ProviderSettings(
      version: 1,
      accounts: [
        api.ProviderAccount(id: 'local-llm', selectedModels: {'llm': _otherLocalModel}),
      ],
      routing: {
        'llm': api.RouteChain(primary: 'modelscope', fallbacks: []),
      },
    ));
    final models = _FakeModels()..failDownload = true;
    await expectLater(
      enableLocalLlm(
        client: backend.client,
        settings: backend.settings,
        catalog: [
          _channel('local-llm', 'Local LLM', capabilities: ['llm'], requiresKey: false, requiresModel: true),
        ],
        modelId: _localModel,
        bootstrap: models.bootstrap,
      ),
      throwsA(isA<StateError>()),
    );
    expect(backend.modelBodies, isEmpty);
    expect(backend.savedBodies, isEmpty);
    expect(backend.settings.routing['llm']!.primary, 'modelscope');
    expect(backend.settings.account('local-llm')!.selectedModels['llm'], _otherLocalModel);
  });

  test('enableLocalLlm respects disabled downloads and cancels stale callers', () async {
    final backend = _FakeBackend(const api.ProviderSettings(
      version: 1,
      accounts: [],
      routing: {},
    ));
    final models = _FakeModels();
    await expectLater(
      enableLocalLlm(
        client: backend.client,
        settings: backend.settings,
        catalog: [],
        modelId: _localModel,
        bootstrap: models.bootstrap,
        allowDownloads: false,
      ),
      throwsA(isA<StateError>()),
    );
    expect(models.downloads, isEmpty);
    expect(backend.savedBodies, isEmpty);

    // Ready on disk: no download, still saved with the exact model.
    models.ready.add('local-llm:$_localModel');
    final saved = await enableLocalLlm(
      client: backend.client,
      settings: backend.settings,
      catalog: [
        _channel('local-llm', 'Local LLM', capabilities: ['llm'], requiresKey: false, requiresModel: true),
      ],
      modelId: _localModel,
      bootstrap: models.bootstrap,
      allowDownloads: false,
    );
    expect(models.downloads, isEmpty);
    expect(backend.modelBodies, hasLength(1));
    expect(saved.routing['llm']!.primary, 'local-llm');

    // Leaving before commit cancels the write.
    final cancelledBackend = _FakeBackend(const api.ProviderSettings(version: 1, accounts: [], routing: {}));
    var calls = 0;
    await expectLater(
      enableLocalLlm(
        client: cancelledBackend.client,
        settings: cancelledBackend.settings,
        catalog: [],
        modelId: _localModel,
        bootstrap: models.bootstrap,
        allowDownloads: false,
        isActive: () => ++calls < 3,
      ),
      throwsA(isA<ProviderEnableCancelled>()),
    );
    expect(cancelledBackend.savedBodies, isEmpty);
  });

  test('enableLocalLlm reaches onProgress(1) before reporting/saving and a cancelled round never does', () async {
    final backend = _FakeBackend(const api.ProviderSettings(version: 1, accounts: [], routing: {}));
    final ready = <String>{};
    final gate = Completer<void>();
    final bootstrap = ModelBootstrap(
      ready: (id, model) async => ready.contains('$id:${model ?? ''}'),
      download: (id, model, onProgress) async {
        onProgress(0.3);
        await gate.future;
        ready.add('$id:${model ?? ''}');
        return 100;
      },
    );
    final token = CancelToken();
    final cancelProgress = <double>[];
    final pending = enableLocalLlm(
      client: backend.client,
      settings: backend.settings,
      catalog: [],
      modelId: _localModel,
      bootstrap: bootstrap,
      cancelToken: token,
      onProgress: cancelProgress.add,
    );
    await Future<void>.delayed(Duration.zero);
    expect(cancelProgress, [0.3]);
    token.cancel('reader cancelled');
    gate.complete();
    await expectLater(pending, throwsA(isA<llm.LocalLlmDownloadCancelled>()));
    expect(cancelProgress, isNot(contains(1.0)), reason: 'a cancelled download never reaches completion');
    expect(backend.modelBodies, isEmpty, reason: 'a cancelled round reports no activation');
    expect(backend.savedBodies, isEmpty);

    // A ready model skips the download; progress 1 still fires before the
    // report PUT and the settings save.
    final readyBackend = _FakeBackend(const api.ProviderSettings(version: 1, accounts: [], routing: {}));
    final readyModels =
        ModelBootstrap(ready: (id, model) async => true, download: (id, model, onProgress) async => 100);
    final readyProgress = <double>[];
    final saved = await enableLocalLlm(
      client: readyBackend.client,
      settings: readyBackend.settings,
      catalog: [],
      modelId: _localModel,
      bootstrap: readyModels,
      cancelToken: CancelToken(),
      onProgress: (p) {
        readyProgress.add(p);
        if (p == 1) {
          expect(readyBackend.modelBodies, isEmpty, reason: 'progress 1 lands before the report PUT');
          expect(readyBackend.savedBodies, isEmpty, reason: 'progress 1 lands before the settings save');
        }
      },
    );
    expect(readyProgress, [1.0]);
    expect(readyBackend.modelBodies, hasLength(1));
    expect(saved.routing['llm']!.primary, 'local-llm');
    expect(readyBackend.savedBodies, hasLength(1));
  });
}
