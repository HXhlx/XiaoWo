import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/local_backend/on_device_models.dart' as models;
import 'package:omi/pages/settings/provider_cards_page.dart';
import 'package:omi/ui/ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _SupportPath extends PathProviderPlatform {
  _SupportPath(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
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

void main() {
  testWidgets('local models collapse into one card with every local engine listed', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final modelRoot = Directory.systemTemp.createTempSync('provider_cards_test');
    models.modelsRootOverrideForTesting = modelRoot.path;
    // A side-loaded Qwen3.5 weight: present models lose the "not downloaded"
    // suffix, absent ones keep it.
    final vlmDir = Directory('${modelRoot.path}/vlm')..createSync(recursive: true);
    File('${vlmDir.path}/edge-llama-qwen3.5-0.8b-q4_k_m.gguf').writeAsBytesSync([1, 2, 3]);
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
              _channel('local-llm', '本地 LLM (llama.cpp)',
                  capabilities: ['llm'],
                  staticModels: {
                    'llm': ['qwen3-0.6b-q4_k_m'],
                    'vision': [
                      'edge-llama-qwen3.5-0.8b-q4_k_m',
                      'cactus-qwen3.5-0.8b-int4',
                      'edge-llama-qwen3.5-2b-q4_k_m',
                      'cactus-qwen3.5-2b-int4',
                    ],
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
        i < 100 &&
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
    expect(find.byKey(const ValueKey('provider_local_llm')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_local_embed')), findsOneWidget);

    // Local utilities live in the same card; the KWS switch waits for its
    // model download.
    expect(find.text('本地唤醒词 (KWS)'), findsOneWidget);
    expect(find.text('说话人分离'), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_model_download_local-kws')), findsNothing);
    expect(find.byKey(const ValueKey('provider_flag_kws')), findsNothing);

    // The local LLM card lists the Qwen3.5 series next to the text default;
    // each id is marked when its own weights are absent. One side-loaded
    // Qwen3.5 weight exists under vlm/, so only that one lacks the suffix.
    await tester.tap(find.byKey(const ValueKey('provider_local_llm')));
    await tester.pumpAndSettle();
    expect(find.text('本地 LLM (llama.cpp)'), findsWidgets);
    await tester.tap(find.text('本地 LLM (llama.cpp)').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_model_local-llm_llm')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('provider_model_local-llm_llm')));
    await tester.pumpAndSettle();
    expect(find.text('qwen3-0.6b-q4_k_m · Not downloaded'), findsWidgets);
    expect(find.text('edge-llama-qwen3.5-0.8b-q4_k_m'), findsOneWidget);
    expect(find.text('cactus-qwen3.5-0.8b-int4 · Not downloaded'), findsOneWidget);
    expect(find.text('edge-llama-qwen3.5-2b-q4_k_m · Not downloaded'), findsOneWidget);
    expect(find.text('cactus-qwen3.5-2b-int4 · Not downloaded'), findsOneWidget);

    await tester.tap(find.text('cactus-qwen3.5-0.8b-int4 · Not downloaded'));
    await tester.pumpAndSettle();
    expect(find.text('cactus-qwen3.5-0.8b-int4 · Not downloaded'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('provider_local_llm')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear selection').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('provider_local_asr')));
    await tester.pumpAndSettle();
    expect(find.textContaining('本地 ASR (Whisper)'), findsWidgets);
    expect(find.text('本地 ASR (SenseVoice) · Not downloaded'), findsOneWidget);

    await tester.tap(find.textContaining('本地 ASR (SenseVoice)').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_model_download_local-sensevoice')), findsNothing);

    // The local engine dropdown can be cleared back to "no local engine".
    await tester.tap(find.byKey(const ValueKey('provider_local_tts')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear selection').last);
    await tester.pumpAndSettle();

    await tester.tap(find.text('MiniMax'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_key_field_minimax')), findsOneWidget);
    // No key yet, so the card must not list models.
    expect(find.byKey(const ValueKey('provider_model_minimax_asr')), findsNothing);

    // The picked local engine becomes the ASR primary route on save.
    await tester.ensureVisible(find.byKey(const ValueKey('provider_cards_save')));
    await tester.tap(find.byKey(const ValueKey('provider_cards_save')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final saved = jsonDecode(savedBody!) as Map<String, dynamic>;
    expect((saved['routing'] as Map)['asr']['primary'], 'local-sensevoice');
    expect((saved['routing'] as Map).containsKey('tts'), isFalse, reason: '清除选择 removes the route');
    final localLlm = (saved['accounts'] as List).cast<Map<String, dynamic>>().firstWhere((a) => a['id'] == 'local-llm');
    expect((localLlm['selectedModels'] as Map)['llm'], 'cactus-qwen3.5-0.8b-int4');
  });
}
