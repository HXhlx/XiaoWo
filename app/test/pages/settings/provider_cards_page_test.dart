import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/local_backend/embedded_backend.dart' show kEmbeddedLocalBackend;
import 'package:omi/local_backend/local_llm_models.dart' as llm;
import 'package:omi/local_backend/model_bootstrap.dart';
import 'package:omi/local_backend/on_device_models.dart' as models;
import 'package:omi/pages/settings/provider_cards_page.dart';
import 'package:omi/ui/ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _SupportPath extends PathProviderPlatform {
  _SupportPath(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
  @override
  Future<String?> getApplicationDocumentsPath() async => path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

Map<String, Object?> _channel(
  String id,
  String label, {
  List<String> capabilities = const [],
  Map<String, List<String>> staticModels = const {},
  bool requiresKey = false,
  bool requiresModel = false,
}) =>
    {
      'id': id,
      'label': label,
      'capabilities': capabilities,
      'staticModels': staticModels,
      'requiresKey': requiresKey,
      'requiresModel': requiresModel,
      'discoverable': false,
    };

/// Minimal in-memory backend for the real guide host (local-llm + one cloud
/// provider). Writes are recorded; setKey marks the provider active.
({ProviderApi api, List<Map<String, dynamic>> saved, List<String> active}) _guideBackend() {
  var document = <String, dynamic>{
    'version': 1,
    'accounts': [
      {'id': 'local-llm'},
    ],
    'routing': {
      'llm': {'primary': '', 'fallbacks': <String>[]},
    },
  };
  final saved = <Map<String, dynamic>>[];
  final active = <String>[];
  final api = ProviderApi(send: (method, path, body) async {
    http.Response json(Object data) => http.Response.bytes(
          utf8.encode(jsonEncode(data)),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
    if (method == 'PUT' && path == 'v1/provider/settings') {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      saved.add(decoded);
      document = decoded;
      return json(decoded);
    }
    if (method == 'PUT' && path == 'v1/provider/model') {
      return json({'status': 'ok', 'activated': true});
    }
    if (method == 'PUT' && path == 'v1/provider/key') {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final id = decoded['id'] as String? ?? '';
      if (id.isNotEmpty && !active.contains(id)) active.add(id);
      return json({'status': 'ok', 'activated': id.isNotEmpty});
    }
    final response = switch (path) {
      'v1/provider/catalog' => {
          'channels': [
            _channel(
              'local-llm',
              '本地 LLM (端侧)',
              capabilities: ['llm'],
              requiresModel: true,
              staticModels: {
                'llm': [
                  'edge-llama-qwen3.5-0.8b-q4_k_m',
                  'cactus-qwen3.5-0.8b-int4',
                  'edge-llama-qwen3.5-2b-q4_k_m',
                  'cactus-qwen3.5-2b-int4',
                ]
              },
            ),
            _channel(
              'minimax',
              'MiniMax',
              capabilities: ['llm'],
              requiresKey: true,
              staticModels: {
                'llm': ['MiniMax-M3']
              },
            ),
          ]
        },
      'v1/provider/settings' => document,
      'v1/provider/active' => {'llm': List<String>.of(active)},
      'v1/provider/flags' => <String, dynamic>{},
      _ => <String, dynamic>{},
    };
    return json(response);
  });
  return (api: api, saved: saved, active: active);
}

Future<void> _openGuide(WidgetTester tester, ProviderApi api, ModelBootstrap bootstrap,
    {VoidCallback? onContinue, VoidCallback? onSkip}) async {
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: ProviderCardsView(
        embedded: true,
        apiClient: api,
        bootstrap: bootstrap,
        onContinue: onContinue ?? () {},
        onSkip: onSkip ?? () {},
      ),
    ),
  ));
  for (var i = 0; i < 300 && find.byKey(const ValueKey('provider_guide')).evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
}

void main() {
  testWidgets('local models collapse into one card with every local engine listed', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final modelRoot = Directory.systemTemp.createTempSync('provider_cards_test');
    models.modelsRootOverrideForTesting = modelRoot.path;
    addTearDown(() {
      models.modelsRootOverrideForTesting = null;
      modelRoot.deleteSync(recursive: true);
    });
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _SupportPath(modelRoot.path);
    addTearDown(() => PathProviderPlatform.instance = previousPaths);

    String? savedBody;
    final api = ProviderApi(send: (method, path, body) async {
      if (method == 'PUT' && path == 'v1/provider/settings') {
        savedBody = body;
        return http.Response.bytes(
          utf8.encode(body),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
      final response = switch (path) {
        'v1/provider/catalog' => {
            'channels': [
              _channel('local-stt', '本地 STT (FunASR)', capabilities: ['asr']),
              _channel('local-whisper', '本地 ASR (Whisper)',
                  capabilities: ['asr'],
                  staticModels: {
                    'asr': ['tiny']
                  },
                  requiresModel: true),
              _channel('local-sensevoice', '本地 ASR (SenseVoice)',
                  capabilities: ['asr'],
                  staticModels: {
                    'asr': ['int8']
                  },
                  requiresModel: true),
              _channel('local-tts', '本地 TTS (speaches)', capabilities: ['tts']),
              _channel('local-llm', '本地 LLM (端侧)',
                  capabilities: ['llm'],
                  staticModels: {
                    'llm': [
                      'edge-llama-qwen3.5-0.8b-q4_k_m',
                      'cactus-qwen3.5-0.8b-int4',
                      'edge-llama-qwen3.5-2b-q4_k_m',
                      'cactus-qwen3.5-2b-int4',
                    ]
                  },
                  requiresModel: true),
              _channel('local-embed', '本地嵌入 (bge)',
                  capabilities: ['embed'],
                  staticModels: {
                    'embed': ['bge-base-zh-v1.5']
                  },
                  requiresModel: true),
              _channel('local-kws', '本地唤醒词 (KWS)', requiresModel: true),
              _channel('local-diar', '说话人分离', requiresModel: true),
              _channel('minimax', 'MiniMax',
                  capabilities: ['asr', 'tts', 'llm', 'vision'],
                  staticModels: {
                    'asr': ['asr-1.0'],
                    'tts': ['speech-2.8-hd'],
                    'llm': ['MiniMax-M3.1-Flash'],
                    'vision': <String>[],
                  },
                  requiresKey: true),
              _channel('modelscope', '魔搭社区',
                  capabilities: ['llm'],
                  staticModels: {
                    'llm': ['deepseek-ai/DeepSeek-V4-Flash-0731']
                  },
                  requiresKey: true),
            ]
          },
        'v1/provider/settings' => {
            'version': 1,
            'accounts': [
              {'id': 'local-stt'},
              {'id': 'local-whisper'},
              {'id': 'local-sensevoice'},
              {'id': 'local-tts'},
              {'id': 'local-llm'},
              {'id': 'local-embed'},
            ],
            'routing': {
              'asr': {'primary': 'local-whisper', 'fallbacks': <String>[]},
              'tts': {'primary': 'local-tts', 'fallbacks': <String>[]},
              'llm': {'primary': '', 'fallbacks': <String>[]},
              'embed': {'primary': 'local-embed', 'fallbacks': <String>[]},
            },
          },
        'v1/provider/active' => {
            'asr': ['local-whisper'],
            'tts': ['local-tts'],
            'llm': <String>[],
            'embed': <String>[],
          },
        'v1/provider/flags' => <String, dynamic>{},
        _ => <String, dynamic>{},
      };
      return http.Response.bytes(
        utf8.encode(jsonEncode(response)),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    });

    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ProviderCardsPage(apiClient: api, autoDownloadModels: false),
    ));
    // The page probes the models dir with real file IO while loading; let
    // those futures finish before the fake-async pump.
    for (var i = 0;
        i < 300 &&
            find.byKey(const ValueKey('provider_card_local')).evaluate().isEmpty &&
            find.byType(OmiLoadingState).evaluate().isNotEmpty;
        i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }

    expect(find.byType(OmiLoadingState), findsNothing);
    expect(find.byKey(const ValueKey('provider_card_local')), findsOneWidget);
    for (final id in [
      'local-stt',
      'local-whisper',
      'local-sensevoice',
      'local-tts',
      'local-llm',
      'local-embed',
      'local-kws',
      'local-diar',
    ]) {
      expect(find.byKey(ValueKey('provider_card_$id')), findsNothing);
    }
    expect(find.text('本地 ASR (SenseVoice)'), findsNothing);
    expect(find.text('本地唤醒词 (KWS)'), findsNothing);
    expect(find.text('MiniMax'), findsOneWidget);
    expect(find.text('魔搭社区'), findsOneWidget);
    expect(find.text('Add a provider card'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('provider_local_header')));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('provider_local_asr')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_local_tts')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_local_llm')), findsNothing);
    expect(find.byKey(const ValueKey('provider_local_model_local-llm_llm')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_local_embed')), findsOneWidget);
    // Embedded builds name the system voice and the short BGE label; other
    // builds keep the catalog labels untouched.
    if (kEmbeddedLocalBackend) {
      expect(find.text('System Default'), findsWidgets);
      expect(find.text('本地 TTS (speaches)'), findsNothing);
      expect(find.text('BGE'), findsWidgets);
      expect(find.text('本地嵌入 (bge)'), findsNothing);
    } else {
      expect(find.text('本地 TTS (speaches)'), findsWidgets);
      expect(find.text('本地嵌入 (bge)'), findsWidgets);
      expect(find.text('BGE'), findsNothing);
    }

    // Local utilities live in the same card; each missing model has its own
    // download entry and the KWS switch still waits for its model.
    expect(find.text('本地唤醒词 (KWS)'), findsOneWidget);
    expect(find.text('说话人分离'), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_model_download_local-kws')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_flag_kws')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('provider_local_asr')));
    await tester.pumpAndSettle();
    expect(find.text('本地 ASR (Whisper)'), findsWidgets);
    expect(find.text('本地 ASR (SenseVoice)'), findsOneWidget);

    await tester.tap(find.text('本地 ASR (SenseVoice)').last);
    await tester.pumpAndSettle();
    // A missing model on the selected local engine offers its own download.
    expect(find.byKey(const ValueKey('provider_model_download_local-sensevoice')), findsOneWidget);
    // The direct download button shows the known size before the tap.
    expect(find.text('Download · 240 MB'), findsWidgets);

    // Picking an ASR engine persists the route immediately (D-B6-7): the PUT
    // reaches the fake without pressing Save. Before the fix only the button
    // saved, so leaving the page silently discarded the new primary.
    expect(savedBody, isNotNull, reason: 'selecting an engine saves the route immediately');
    final pick = jsonDecode(savedBody!) as Map<String, dynamic>;
    expect((pick['routing'] as Map)['asr']['primary'], 'local-sensevoice',
        reason: 'the picked engine is the new primary');
    expect((pick['routing'] as Map)['asr']['fallbacks'], contains('local-whisper'),
        reason: 'the old primary stays as a fallback (D-B3-5)');

    // The local engine dropdown can be cleared back to "no local engine".
    await tester.tap(find.byKey(const ValueKey('provider_local_tts')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Leave Off').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('MiniMax'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_key_field_minimax')), findsOneWidget);
    // No key yet, so the card must not list models.
    expect(find.byKey(const ValueKey('provider_model_minimax_asr')), findsNothing);

    // The picked local engine becomes the ASR primary route on save, and the
    // previous primary stays as a fallback rather than being dropped (D-B3-5).
    await tester.ensureVisible(find.byKey(const ValueKey('provider_cards_save')));
    await tester.tap(find.byKey(const ValueKey('provider_cards_save')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final saved = jsonDecode(savedBody!) as Map<String, dynamic>;
    expect((saved['routing'] as Map)['asr']['primary'], 'local-sensevoice');
    expect((saved['routing'] as Map)['asr']['fallbacks'], contains('local-whisper'));
    expect((saved['routing'] as Map).containsKey('tts'), isFalse, reason: '清除选择 removes the route');
  });

  testWidgets(
      'the local LLM card offers the four models and forgets the old '
      'download when another one is picked', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final modelRoot = Directory.systemTemp.createTempSync('provider_cards_llm_test');
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _SupportPath(modelRoot.path);
    addTearDown(() {
      PathProviderPlatform.instance = previousPaths;
      modelRoot.deleteSync(recursive: true);
    });
    // The picked model is the Cactus 0.8B, and its weights are on disk: the
    // card counts as ready and its route is live. Real file IO needs the
    // test's async escape hatch.
    await tester.runAsync(() async {
      final cactusDir = Directory('${modelRoot.path}/models/qwen3.5-0.8b');
      await cactusDir.create(recursive: true);
      await File('${cactusDir.path}/layer_0.weights').writeAsBytes([1]);
    });

    String? savedBody;
    final api = ProviderApi(send: (method, path, body) async {
      if (method == 'PUT' && path == 'v1/provider/settings') {
        savedBody = body;
        return http.Response.bytes(
          utf8.encode(body),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
      final response = switch (path) {
        'v1/provider/catalog' => {
            'channels': [
              _channel('local-whisper', '本地 ASR (Whisper)',
                  capabilities: ['asr'],
                  staticModels: {
                    'asr': ['tiny', 'base', 'small']
                  },
                  requiresModel: true),
              _channel('local-llm', '本地 LLM (端侧)',
                  capabilities: ['llm'],
                  staticModels: {
                    'llm': [
                      'edge-llama-qwen3.5-0.8b-q4_k_m',
                      'cactus-qwen3.5-0.8b-int4',
                      'edge-llama-qwen3.5-2b-q4_k_m',
                      'cactus-qwen3.5-2b-int4',
                    ]
                  },
                  requiresModel: true),
            ]
          },
        'v1/provider/settings' => {
            'version': 1,
            'accounts': [
              {
                'id': 'local-llm',
                'selectedModels': {'llm': 'cactus-qwen3.5-0.8b-int4'},
              },
            ],
            'routing': {
              'llm': {'primary': 'local-llm', 'fallbacks': <String>[]},
            },
          },
        'v1/provider/active' => {
            'llm': ['local-llm'],
          },
        'v1/provider/flags' => <String, dynamic>{},
        _ => <String, dynamic>{},
      };
      return http.Response.bytes(
        utf8.encode(jsonEncode(response)),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    });

    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ProviderCardsPage(apiClient: api, autoDownloadModels: false),
    ));
    for (var i = 0; i < 300 && find.byKey(const ValueKey('provider_card_local')).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }

    // The picked model is on disk and active, so nothing is pending and the
    // enable action is hidden.
    expect(find.byKey(const ValueKey('provider_models_download')), findsNothing);
    expect(find.byKey(const ValueKey('provider_local_llm_enable')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('provider_local_header')));
    await tester.pumpAndSettle();

    // The card carries the one friendly model entry; the raw ids and the raw
    // catalog label stay out of the settings UI.
    expect(find.text('本地 LLM (端侧)'), findsNothing);
    final dropdown = find.byKey(const ValueKey('provider_local_model_local-llm_llm'));
    expect(dropdown, findsOneWidget);
    expect(find.text('cactus-qwen3.5-0.8b-int4'), findsNothing);
    // A catalog entry without a downloader is not a choice: whisper's
    // 'base' and 'small' are never fetched, so the local card must not
    // offer them.
    expect(
      find.byKey(const ValueKey('provider_local_model_local-whisper_asr')),
      findsNothing,
    );
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    for (final key in [
      'provider_llm_default',
      'provider_llm_light',
      'provider_llm_standard',
      'provider_llm_edge',
      'provider_llm_cactus',
      'provider_llm_confirm',
    ]) {
      expect(find.byKey(ValueKey(key)), findsOneWidget, reason: '$key is offered');
    }

    // Picking another model drops the old download: the entry is not ready
    // any more and offers the explicit download-and-enable step instead of a
    // silent queue.
    await tester.tap(find.byKey(const ValueKey('provider_llm_standard')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider_llm_edge')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider_llm_confirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_models_download')), findsNothing);
    expect(find.byKey(const ValueKey('provider_local_llm_enable')), findsOneWidget);

    // The pick persists with the save.
    await tester.ensureVisible(find.byKey(const ValueKey('provider_cards_save')));
    await tester.tap(find.byKey(const ValueKey('provider_cards_save')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(savedBody, isNotNull);
    final saved = jsonDecode(savedBody!) as Map<String, dynamic>;
    final accounts = (saved['accounts'] as List).cast<Map<String, dynamic>>();
    final llm = accounts.firstWhere((a) => a['id'] == 'local-llm');
    expect((llm['selectedModels'] as Map)['llm'], 'edge-llama-qwen3.5-2b-q4_k_m');
  });

  testWidgets('local LLM model pick persists without the Save button', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final modelRoot = Directory.systemTemp.createTempSync('provider_cards_persist_test');
    models.modelsRootOverrideForTesting = modelRoot.path;
    addTearDown(() => models.modelsRootOverrideForTesting = null);
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _SupportPath(modelRoot.path);
    addTearDown(() {
      PathProviderPlatform.instance = previousPaths;
      modelRoot.deleteSync(recursive: true);
    });
    // The fake backend holds the document, so a rebuilt page reads back what a
    // PUT saved; this does not claim a real process restart.
    Map<String, dynamic> document = {
      'version': 1,
      'accounts': [
        {
          'id': 'local-llm',
          'selectedModels': {'llm': 'cactus-qwen3.5-0.8b-int4'},
        },
      ],
      'routing': {
        'llm': {'primary': 'local-llm', 'fallbacks': <String>[]},
      },
    };
    String? savedBody;
    final api = ProviderApi(send: (method, path, body) async {
      if (method == 'PUT' && path == 'v1/provider/settings') {
        savedBody = body;
        document = jsonDecode(body) as Map<String, dynamic>;
        return http.Response.bytes(
          utf8.encode(body),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }
      final response = switch (path) {
        'v1/provider/catalog' => {
            'channels': [
              _channel('local-llm', '本地 LLM (端侧)',
                  capabilities: ['llm'],
                  staticModels: {
                    'llm': [
                      'edge-llama-qwen3.5-0.8b-q4_k_m',
                      'cactus-qwen3.5-0.8b-int4',
                      'edge-llama-qwen3.5-2b-q4_k_m',
                      'cactus-qwen3.5-2b-int4',
                    ]
                  },
                  requiresModel: true),
            ]
          },
        'v1/provider/settings' => document,
        'v1/provider/active' => {
            'llm': ['local-llm'],
          },
        'v1/provider/flags' => <String, dynamic>{},
        _ => <String, dynamic>{},
      };
      return http.Response.bytes(
        utf8.encode(jsonEncode(response)),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
    });

    Future<void> openLocalCard() async {
      await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ProviderCardsPage(apiClient: api, autoDownloadModels: false),
      ));
      for (var i = 0; i < 300 && find.byKey(const ValueKey('provider_card_local')).evaluate().isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      final header = find.byKey(const ValueKey('provider_local_header'));
      if (header.evaluate().isNotEmpty) {
        await tester.tap(header);
        await tester.pumpAndSettle();
      }
      for (var i = 0;
          i < 300 && find.byKey(const ValueKey('provider_local_model_local-llm_llm')).evaluate().isEmpty;
          i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
    }

    await openLocalCard();
    await tester.tap(find.byKey(const ValueKey('provider_local_model_local-llm_llm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider_llm_standard')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider_llm_edge')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider_llm_confirm')));
    // No bottom Save tap: the pick itself must have written the document.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();

    expect(savedBody, isNotNull, reason: 'picking a model saves immediately, without pressing Save');
    final saved = jsonDecode(savedBody!) as Map<String, dynamic>;
    final accounts = (saved['accounts'] as List).cast<Map<String, dynamic>>();
    final llm = accounts.firstWhere((a) => a['id'] == 'local-llm');
    expect((llm['selectedModels'] as Map)['llm'], 'edge-llama-qwen3.5-2b-q4_k_m');

    // Rebuild the page against the same backend: the stored choice is read
    // back on load instead of showing "clear selection" again.
    // A fresh read through the same backend - the exact call _load uses on
    // page start - returns the picked model. This is not a process restart.
    final reread = await api.getSettings();
    expect(
      reread.account('local-llm')!.selectedModels['llm'],
      'edge-llama-qwen3.5-2b-q4_k_m',
    );
  });

  testWidgets('an SDK cancellation the reader did not request is a failure, not enabled', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final backend = _guideBackend();
    final model = llm.kLocalLlmModels.first.id;
    final bootstrap = ModelBootstrap(
      ready: (id, m) async => false,
      download: (id, m, onProgress) async => throw llm.LocalLlmDownloadCancelled(model),
    );
    await _openGuide(tester, backend.api, bootstrap);
    expect(find.byKey(const ValueKey('provider_guide')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    for (var i = 0; i < 200 && find.text('Try Again').evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }

    expect(find.text('Try Again'), findsOneWidget, reason: 'the failure is retryable');
    expect(find.text('Q&A and summaries are on'), findsNothing);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsOneWidget);
    expect(backend.saved, isEmpty, reason: 'a failed download never writes the route');
  });

  testWidgets('cloud enable stores the key once and a second edit reuses it', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final backend = _guideBackend();
    final bootstrap = ModelBootstrap(
      ready: (id, m) async => true,
      download: (id, m, onProgress) async => 100,
    );
    await _openGuide(tester, backend.api, bootstrap);
    expect(find.byKey(const ValueKey('provider_guide')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('provider_guide_cloud_key')), 'secret-key');
    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud_model')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('MiniMax-M3').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud_confirm')));
    for (var i = 0; i < 200 && backend.saved.isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }

    expect(backend.saved, hasLength(1));
    expect(backend.active, contains('minimax'));
    expect(backend.saved.single.toString().contains('secret-key'), isFalse);
    final accounts = (backend.saved.single['accounts'] as List).cast<Map<String, dynamic>>();
    final minimax = accounts.firstWhere((a) => a['id'] == 'minimax');
    expect((minimax['selectedModels'] as Map)['llm'], 'MiniMax-M3');

    // Editing again reuses the stored credential: no key field, model kept.
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_guide_cloud_key')), findsNothing);
    expect(find.text('Activated'), findsOneWidget);
    expect(find.text('MiniMax-M3'), findsWidgets);
  });
}
