import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/local_backend/local_llm_models.dart' as llm;
import 'package:omi/local_backend/model_bootstrap.dart';
import 'package:omi/pages/settings/provider_cards_page.dart';
import 'package:omi/ui/ui.dart';

const String kEdgeLight = 'edge-llama-qwen3.5-0.8b-q4_k_m';
const String kCactusLight = 'cactus-qwen3.5-0.8b-int4';
const String kCloudModel = 'MiniMax-M3.1-Flash';

ProviderChannel _localLlmChannel() => const ProviderChannel(
      id: 'local-llm',
      label: 'Local LLM',
      capabilities: ['llm'],
      staticModels: {
        'llm': [
          kEdgeLight,
          kCactusLight,
          'edge-llama-qwen3.5-2b-q4_k_m',
          'cactus-qwen3.5-2b-int4',
        ]
      },
      requiresKey: false,
      requiresModel: true,
      discoverable: false,
    );

ProviderChannel _cloudChannel() => const ProviderChannel(
      id: 'minimax',
      label: 'MiniMax',
      capabilities: ['llm'],
      staticModels: {
        'llm': [kCloudModel]
      },
      requiresKey: true,
      discoverable: false,
    );

ProviderChannel _whisperChannel() => const ProviderChannel(
      id: 'local-whisper',
      label: 'Local ASR (Whisper)',
      capabilities: ['asr'],
      staticModels: {
        'asr': ['tiny']
      },
      requiresKey: false,
      requiresModel: true,
      discoverable: false,
    );

Map<String, Object?> _channelJson(ProviderChannel c) => {
      'id': c.id,
      'label': c.label,
      'capabilities': c.capabilities,
      'staticModels': c.staticModels,
      'requiresKey': c.requiresKey,
      'requiresModel': c.requiresModel,
      'discoverable': c.discoverable,
    };

class _FakeBackend {
  _FakeBackend({required this.catalog, required this.document, List<String>? active})
      : active = active ?? const <String>[];

  final List<ProviderChannel> catalog;
  ProviderSettings document;
  List<String> active;
  bool failSettings = false;
  bool failCatalog = false;
  Completer<void>? catalogGate;

  final List<String> calls = [];
  final List<Map<String, dynamic>> settingWrites = [];
  final List<Map<String, dynamic>> keyWrites = [];
  final List<Map<String, dynamic>> modelWrites = [];

  http.Response _json(Object value, [int status = 200]) => http.Response.bytes(
        utf8.encode(jsonEncode(value)),
        status,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );

  Future<http.Response> send(String method, String path, String body) async {
    calls.add('$method $path');
    switch ((method, path)) {
      case ('GET', 'v1/provider/catalog'):
        if (catalogGate != null) await catalogGate!.future;
        if (failCatalog) return _json({'detail': 'no'}, 500);
        return _json({'channels': catalog.map(_channelJson).toList()});
      case ('GET', 'v1/provider/settings'):
        return _json(document.toJson());
      case ('GET', 'v1/provider/active'):
        return _json({'llm': active});
      case ('GET', 'v1/provider/flags'):
        return _json(<String, dynamic>{});
      case ('PUT', 'v1/provider/settings'):
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        settingWrites.add(decoded);
        if (failSettings) return _json({'detail': 'no'}, 500);
        document = ProviderSettings.fromJson(decoded);
        return _json(decoded);
      case ('PUT', 'v1/provider/key'):
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        keyWrites.add(decoded);
        final id = decoded['id'] as String;
        if (!active.contains(id)) active = [...active, id];
        return _json({'activated': true});
      case ('PUT', 'v1/provider/model'):
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        modelWrites.add(decoded);
        return _json({'activated': true});
      case ('DELETE', 'v1/provider/model'):
        return _json({'activated': false});
      case ('POST', 'v1/provider/discover'):
        return _json({'models': <String>[]});
      default:
        return _json({'detail': 'not found'}, 404);
    }
  }

  int get writes => calls.where((c) => !c.startsWith('GET ')).length;
}

class _FakeBootstrap {
  _FakeBootstrap({Set<String>? ready}) : ready = ready ?? <String>{};

  final Set<String> ready;
  final List<List<String>> downloads = [];
  final List<String> readyProbes = [];
  Completer<void>? gate;
  double progress = 0;

  ModelBootstrap get instance => ModelBootstrap(
        ready: (id, model) async {
          readyProbes.add('$id:${model ?? ''}');
          return ready.contains(model ?? '');
        },
        download: (id, model, onProgress) async {
          downloads.add([id, model ?? '']);
          if (gate != null) await gate!.future;
          progress = 0.5;
          onProgress(0.5);
          ready.add(model ?? '');
          return llm.localLlmModelOrFallback(model).sizeBytes;
        },
      );
}

Future<void> _pumpView(
  WidgetTester tester, {
  required _FakeBackend backend,
  required _FakeBootstrap bootstrap,
  required List<String> log,
  bool autoDownload = true,
  Size size = const Size(390, 844),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: ProviderCardsView(
        apiClient: ProviderApi(send: backend.send),
        embedded: true,
        autoDownloadModels: autoDownload,
        bootstrap: bootstrap.instance,
        onContinue: () => log.add('continue'),
        onSkip: () => log.add('skip'),
      ),
    ),
  ));
  for (var i = 0; i < 20 && find.byKey(const ValueKey('provider_guide')).evaluate().isEmpty; i++) {
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

AppLocalizations _l10n(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byKey(const ValueKey('provider_guide'))));

void main() {
  testWidgets('the embedded flow renders the guide, never the old cards, and reads only', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel(), _cloudChannel(), _whisperChannel()],
      document: const ProviderSettings(
        version: 1,
        accounts: [ProviderAccount(id: 'local-llm'), ProviderAccount(id: 'local-whisper')],
        routing: {
          'asr': RouteChain(primary: 'local-whisper'),
          'llm': RouteChain(),
        },
      ),
    );
    final bootstrap = _FakeBootstrap();
    final log = <String>[];
    await _pumpView(tester, backend: backend, bootstrap: bootstrap, log: log);

    expect(find.byKey(const ValueKey('provider_guide')), findsOneWidget);
    // The retired list surface must not come back in onboarding.
    expect(find.byKey(const ValueKey('provider_card_local')), findsNothing);
    expect(find.byKey(const ValueKey('provider_local_header')), findsNothing);
    expect(find.byKey(const ValueKey('provider_unified_channel')), findsNothing);
    expect(find.byKey(const ValueKey('provider_route_llm')), findsNothing);
    expect(find.byKey(const ValueKey('provider_cards_save')), findsNothing);

    expect(backend.writes, 0, reason: 'opening the step must not write anything');
    expect(bootstrap.downloads, isEmpty, reason: 'opening the step must not download anything');
    expect(log, isEmpty);
  });

  testWidgets('skipping leaves without any write or download', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel(), _cloudChannel()],
      document: const ProviderSettings(version: 1, accounts: [], routing: {'llm': RouteChain()}),
    );
    final bootstrap = _FakeBootstrap();
    final log = <String>[];
    await _pumpView(tester, backend: backend, bootstrap: bootstrap, log: log);

    await tester.tap(find.byKey(const ValueKey('provider_cards_skip')));
    await tester.pumpAndSettle();

    expect(log, ['skip']);
    expect(backend.writes, 0);
    expect(bootstrap.downloads, isEmpty);
  });

  testWidgets('a local enable downloads only the picked model and writes one settings document', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel(), _cloudChannel(), _whisperChannel()],
      document: const ProviderSettings(
        version: 1,
        accounts: [ProviderAccount(id: 'local-llm'), ProviderAccount(id: 'local-whisper')],
        routing: {
          'asr': RouteChain(primary: 'local-whisper'),
          'llm': RouteChain(primary: '', fallbacks: []),
        },
      ),
    );
    final bootstrap = _FakeBootstrap();
    final log = <String>[];
    await _pumpView(tester, backend: backend, bootstrap: bootstrap, log: log);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();

    expect(
        bootstrap.downloads,
        [
          ['local-llm', kEdgeLight]
        ],
        reason: 'only the routed local LLM downloads; no ASR/other ability is pulled');
    expect(backend.modelWrites.single['model'], kEdgeLight);
    expect(backend.settingWrites, hasLength(1));
    final saved = backend.settingWrites.single;
    final accounts = (saved['accounts'] as List).cast<Map<String, dynamic>>();
    final local = accounts.firstWhere((a) => a['id'] == 'local-llm');
    expect((local['selectedModels'] as Map)['llm'], kEdgeLight);
    final routing = saved['routing'] as Map;
    expect((routing['llm'] as Map)['primary'], 'local-llm');
    expect((routing['llm'] as Map)['fallbacks'], isNot(contains('local-llm')));
    expect((routing['asr'] as Map)['primary'], 'local-whisper', reason: 'other services stay untouched');

    expect(log, isEmpty, reason: 'enabling alone must not move the flow on');
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    expect(log, ['continue']);
  });

  testWidgets('a settings save failure keeps the reader on the step and does not switch the route', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel()],
      document: const ProviderSettings(version: 1, accounts: [], routing: {'llm': RouteChain()}),
    );
    backend.failSettings = true;
    final bootstrap = _FakeBootstrap();
    final log = <String>[];
    await _pumpView(tester, backend: backend, bootstrap: bootstrap, log: log);
    final l10n = _l10n(tester);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();

    expect(log, isEmpty, reason: 'a failed save must not enter pairing');
    expect(backend.settingWrites, hasLength(1));
    expect(backend.document.routing['llm']?.primary ?? '', isEmpty, reason: 'route stays unswitched');
    expect(find.byKey(const ValueKey('provider_guide')), findsOneWidget);
    expect(find.text(l10n.providerSaveFailed), findsOneWidget);

    backend.failSettings = false;
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();

    expect(backend.document.routing['llm']?.primary, 'local-llm');
    expect(find.text(l10n.providerGuideReady), findsOneWidget);
    expect(log, isEmpty);
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    expect(log, ['continue']);
  });

  testWidgets('an active local route with missing weights is not offered as enabled', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel()],
      document: const ProviderSettings(
        version: 1,
        accounts: [ProviderAccount(id: 'local-llm')],
        routing: {'llm': RouteChain(primary: 'local-llm')},
      ),
      active: const ['local-llm'],
    );
    final bootstrap = _FakeBootstrap(ready: <String>{});
    final log = <String>[];
    await _pumpView(tester, backend: backend, bootstrap: bootstrap, log: log);
    final l10n = _l10n(tester);

    expect(bootstrap.readyProbes, contains('local-llm:$kEdgeLight'));
    expect(find.text(l10n.providerGuideReady), findsNothing);
    expect(find.text(l10n.continueButton), findsNothing);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsOneWidget);
    expect(backend.writes, 0);

    await tester.tap(find.byKey(const ValueKey('provider_cards_skip')));
    await tester.pumpAndSettle();
    expect(log, ['skip']);
    expect(bootstrap.downloads, isEmpty);
    expect(backend.writes, 0);
  });

  testWidgets('cloud enable stores the key separately and never in the settings document', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel(), _cloudChannel()],
      document: const ProviderSettings(version: 1, accounts: [], routing: {'llm': RouteChain()}),
    );
    final bootstrap = _FakeBootstrap();
    final log = <String>[];
    await _pumpView(tester, backend: backend, bootstrap: bootstrap, log: log);

    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();

    expect(backend.writes, 0, reason: 'opening the form writes nothing');
    await tester.enterText(find.byKey(const ValueKey('provider_guide_cloud_key')), 'fixture-key');
    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud_confirm')));
    await tester.pumpAndSettle();

    expect(backend.keyWrites.single, {'id': 'minimax', 'key': 'fixture-key'});
    expect(backend.settingWrites, hasLength(1));
    final saved = backend.settingWrites.single;
    expect(saved.toString(), isNot(contains('fixture-key')));
    expect((saved['routing'] as Map)['llm']['primary'], 'minimax');
    final accounts = (saved['accounts'] as List).cast<Map<String, dynamic>>();
    final minimax = accounts.firstWhere((a) => a['id'] == 'minimax');
    expect((minimax['selectedModels'] as Map?)?.containsKey('llm') ?? false, isFalse,
        reason: 'an empty model keeps the provider default instead of pinning one');
    expect(log, isEmpty);
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    expect(log, ['continue']);
  });

  testWidgets('a download finishing after the host left writes no route', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel()],
      document: const ProviderSettings(version: 1, accounts: [], routing: {'llm': RouteChain()}),
    );
    final bootstrap = _FakeBootstrap()..gate = Completer<void>();
    final log = <String>[];
    await _pumpView(tester, backend: backend, bootstrap: bootstrap, log: log);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pump();
    expect(bootstrap.downloads, hasLength(1));

    // The host leaves while the model is still downloading.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    bootstrap.gate!.complete();
    await tester.pumpAndSettle();

    expect(backend.settingWrites, isEmpty, reason: 'a stale completion must not switch the route');
    expect(backend.document.routing['llm']?.primary ?? '', isEmpty);
    expect(log, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failed load names the cause and still allows Set Up Later', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel()],
      document: const ProviderSettings(version: 1, accounts: [], routing: {'llm': RouteChain()}),
    )..failCatalog = true;
    final bootstrap = _FakeBootstrap();
    final log = <String>[];
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ProviderCardsView(
          apiClient: ProviderApi(send: backend.send),
          embedded: true,
          bootstrap: bootstrap.instance,
          onContinue: () => log.add('continue'),
          onSkip: () => log.add('skip'),
        ),
      ),
    ));
    for (var i = 0; i < 20 && find.byType(OmiErrorState).evaluate().isEmpty; i++) {
      await tester.pump();
    }
    final l10n = AppLocalizations.of(tester.element(find.byType(ProviderCardsView)));
    expect(find.text(l10n.couldNotLoadNotificationSettings), findsOneWidget);
    expect(find.text(l10n.tryAgain), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsOneWidget);
    expect(backend.writes, 0);

    await tester.tap(find.byKey(const ValueKey('provider_cards_skip')));
    await tester.pump();
    expect(log, ['skip']);
    expect(bootstrap.downloads, isEmpty);
  });

  testWidgets('a slow catalog load still offers Set Up Later with no writes', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel(), _cloudChannel()],
      document: const ProviderSettings(version: 1, accounts: [], routing: {'llm': RouteChain()}),
    )..catalogGate = Completer<void>();
    final bootstrap = _FakeBootstrap();
    final log = <String>[];
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ProviderCardsView(
          apiClient: ProviderApi(send: backend.send),
          embedded: true,
          bootstrap: bootstrap.instance,
          onContinue: () => log.add('continue'),
          onSkip: () => log.add('skip'),
        ),
      ),
    ));
    await tester.pump();
    expect(find.byKey(const ValueKey('provider_guide')), findsNothing);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('provider_cards_skip')));
    await tester.pump();
    expect(log, ['skip']);
    expect(backend.writes, 0);
    expect(bootstrap.downloads, isEmpty);

    backend.catalogGate!.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('cancelling through the real host leaves the route alone after a late download', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel()],
      document: const ProviderSettings(version: 1, accounts: [], routing: {'llm': RouteChain()}),
    );
    final bootstrap = _FakeBootstrap()..gate = Completer<void>();
    final log = <String>[];
    await _pumpView(tester, backend: backend, bootstrap: bootstrap, log: log);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pump();
    expect(bootstrap.downloads, hasLength(1));
    expect(find.byKey(const ValueKey('provider_guide_cancel_download')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('provider_guide_cancel_download')));
    await tester.pump();
    expect(find.byKey(const ValueKey('provider_guide_cancel_download')), findsNothing);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_models_progress')), findsNothing);

    // The cancelled download finishing late must not register, save or move on.
    bootstrap.gate!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(backend.modelWrites, isEmpty);
    expect(backend.settingWrites, isEmpty);
    expect(backend.document.routing['llm']?.primary ?? '', isEmpty);
    expect(log, isEmpty);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('provider_cards_skip')));
    await tester.pump();
    expect(log, ['skip']);
  });

  testWidgets('after cancelling, the same model can be enabled again in one flow', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel()],
      document: const ProviderSettings(version: 1, accounts: [], routing: {'llm': RouteChain()}),
    );
    final bootstrap = _FakeBootstrap()..gate = Completer<void>();
    final log = <String>[];
    await _pumpView(tester, backend: backend, bootstrap: bootstrap, log: log);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('provider_guide_cancel_download')));
    await tester.pump();
    bootstrap.gate!.complete();
    await tester.pump();
    expect(backend.settingWrites, isEmpty);
    expect(log, isEmpty);

    // Retry: the cancelled round must not have left the host busy or stale.
    bootstrap.gate = null;
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();

    expect(backend.settingWrites, hasLength(1));
    expect((backend.settingWrites.single['routing'] as Map)['llm']['primary'], 'local-llm');
    final accounts = (backend.settingWrites.single['accounts'] as List).cast<Map<String, dynamic>>();
    final local = accounts.firstWhere((a) => a['id'] == 'local-llm');
    expect((local['selectedModels'] as Map)['llm'], kEdgeLight);
    expect(find.byKey(const ValueKey('provider_guide_cancel_download')), findsNothing);
    expect(log, isEmpty);
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    expect(log, ['continue']);
  });

  testWidgets('the embedded guide tolerates 320 pt and 200% text', (tester) async {
    final backend = _FakeBackend(
      catalog: [_localLlmChannel(), _cloudChannel()],
      document: const ProviderSettings(version: 1, accounts: [], routing: {'llm': RouteChain()}),
    );
    final bootstrap = _FakeBootstrap();
    final log = <String>[];
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: ProviderCardsView(
        apiClient: ProviderApi(send: backend.send),
        embedded: true,
        bootstrap: bootstrap.instance,
        onContinue: () => log.add('continue'),
        onSkip: () => log.add('skip'),
      ),
    ));
    for (var i = 0; i < 20 && find.byKey(const ValueKey('provider_guide')).evaluate().isEmpty; i++) {
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_guide')), findsOneWidget);
    final exception = tester.takeException();
    expect(
      exception,
      isNull,
      reason: exception is FlutterError ? exception.toStringDeep() : '$exception',
    );
  });
}
