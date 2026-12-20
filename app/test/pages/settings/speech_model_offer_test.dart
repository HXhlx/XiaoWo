import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/env/local_fork.dart' as env;
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/local_backend/embedded_backend.dart';
import 'package:omi/local_backend/model_bootstrap.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/models/custom_stt_config.dart';
import 'package:omi/models/stt_provider.dart';
import 'package:omi/pages/settings/speech_model_offer.dart';
import 'package:omi/ui/ui.dart';

/// Real directory IO is synchronous here: inside `testWidgets`'s fake async,
/// an awaited `Directory.createTemp` / `writeAsBytes` never completes.
Directory _emptyModelsDir() {
  final dir = Directory.systemTemp.createTempSync('xw_models_');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

/// Lets a real async file probe finish while the test clock is fake.
Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
  await tester.pump();
}

/// Lets a real async probe run to completion when its outcome is "still hidden".
Future<void> _letRealIOFinish(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump();
  }
}

/// The build the tests are running in: only its own defines can decide.
const _compiledIn = env.localFork && kEmbeddedLocalBackend;

const _offerKey = Key('speech_model_offer_download');

/// A fake `/v1/provider/*` surface: read-only endpoints answer, the one write
/// (the model report) is recorded so a test can prove nothing was written
/// before the tap.
class _Backend {
  _Backend(
      {RouteChain? asr,
      this.active = const {
        'asr': ['local-asr-system', 'local-stt']
      }})
      : asr = asr ??
            const RouteChain(
              primary: 'local-asr-system',
              fallbacks: ['local-sensevoice', 'local-whisper', 'local-stt', 'siliconflow', 'unisound'],
            );

  RouteChain asr;
  Map<String, List<String>> active;
  final List<Map<String, dynamic>> reports = [];
  int settingsReads = 0;
  int activeReads = 0;
  bool failSettings = false;
  bool failReport = false;

  late final ProviderApi client = ProviderApi(send: (method, path, body) async {
    if (method == 'GET' && path == 'v1/provider/settings') {
      settingsReads++;
      if (failSettings) return http.Response('down', 503);
      return _json({
        'version': 1,
        'accounts': const [],
        'routing': {'asr': asr.toJson()},
      });
    }
    if (method == 'GET' && path == 'v1/provider/active') {
      activeReads++;
      return _json(active);
    }
    if (method == 'PUT' && path == 'v1/provider/model') {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      reports.add(decoded);
      if (failReport) return http.Response('nope', 500);
      final id = decoded['id'] as String;
      if (!(active['asr'] ?? const <String>[]).contains(id)) {
        active = {
          ...active,
          'asr': [...(active['asr'] ?? const <String>[]), id]
        };
      }
      return _json({'status': 'ok', 'activated': true});
    }
    return http.Response('unexpected $method $path', 404);
  });

  static http.Response _json(Object body) => http.Response.bytes(
        utf8.encode(jsonEncode(body)),
        200,
        headers: const {'content-type': 'application/json; charset=utf-8'},
      );
}

class _Models {
  _Models({Set<String>? ready}) : ready = {...?ready};

  final Set<String> ready;
  final List<String> downloads = [];
  bool failDownload = false;
  Completer<void>? gate;

  late final ModelBootstrap bootstrap = ModelBootstrap(
    ready: (id, model) async => ready.contains(id),
    download: (id, model, onProgress) async {
      downloads.add(id);
      onProgress(0.5);
      if (gate != null) await gate!.future;
      if (failDownload) throw StateError('offline');
      ready.add(id);
      return kOnDeviceModelSizeBytes[id] ?? 0;
    },
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required _Backend backend,
  required _Models models,
  bool? enabled,
}) async {
  await tester.pumpWidget(MaterialApp(
    theme: buildOmiTheme(),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: const [Locale('en')],
    home: Scaffold(
      body: SpeechModelOffer(enabled: enabled, bootstrap: models.bootstrap, apiClient: backend.client),
    ),
  ));
  // The probe awaits a real directory read; fake time alone never runs it.
  await tester.pump();
  await _letRealIOFinish(tester);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() async {
    modelsRootOverrideForTesting = _emptyModelsDir().path;
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  tearDown(() => modelsRootOverrideForTesting = null);

  testWidgets('the build defines decide before any network read', (tester) async {
    final backend = _Backend();
    final models = _Models();
    await _pump(tester, backend: backend, models: models);

    if (_compiledIn) {
      expect(find.byKey(_offerKey), findsOneWidget);
      expect(backend.settingsReads, greaterThan(0));
    } else {
      expect(find.byKey(_offerKey), findsNothing);
      expect(backend.settingsReads, 0, reason: 'a build without the embedded local backend never probes');
      expect(models.downloads, isEmpty);
    }
  });

  testWidgets('an explicit false hides the offer without reading', (tester) async {
    final backend = _Backend();
    final models = _Models();
    await _pump(tester, backend: backend, models: models, enabled: false);

    expect(find.byKey(_offerKey), findsNothing);
    expect(backend.settingsReads, 0);
    expect(backend.reports, isEmpty);
  });

  testWidgets('a missing route offers the one model; reading writes nothing and one tap downloads it', (tester) async {
    final backend = _Backend();
    final models = _Models();
    await _pump(tester, backend: backend, models: models, enabled: true);

    expect(find.text('Download a speech model to turn recordings into text.'), findsOneWidget);
    expect(find.text('Download Speech Model · 240 MB'), findsOneWidget);
    expect(backend.reports, isEmpty, reason: 'the probe is read-only');
    expect(models.downloads, isEmpty, reason: 'nothing downloads until the reader taps');

    await tester.tap(find.byKey(_offerKey));
    await tester.pumpAndSettle();

    expect(models.downloads, ['local-sensevoice'], reason: 'one tap, one named model');
    expect(backend.reports, hasLength(1));
    expect(backend.reports.single, {'id': 'local-sensevoice', 'sizeBytes': 239549435});
    expect(find.byKey(_offerKey), findsNothing, reason: 'the route is usable now');
  });

  testWidgets('bytes already on disk offer a repair, not a 240 MB download, and skip the network', (tester) async {
    final backend = _Backend();
    final models = _Models(ready: {'local-sensevoice'});
    await _pump(tester, backend: backend, models: models, enabled: true);

    expect(find.byKey(_offerKey), findsOneWidget);
    expect(find.text('Model downloaded'), findsOneWidget);
    expect(find.text('Try Again'), findsOneWidget);
    expect(find.textContaining('240 MB'), findsNothing, reason: 'the model is already on disk');

    await tester.tap(find.byKey(_offerKey));
    await tester.pumpAndSettle();

    expect(models.downloads, isEmpty, reason: 'the shared queue skips the network for on-disk bytes');
    expect(backend.reports, hasLength(1));
    expect(find.byKey(_offerKey), findsNothing);
  });

  testWidgets('while downloading, the progress stays visible beside the busy button', (tester) async {
    final backend = _Backend();
    final models = _Models()..gate = Completer<void>();
    await _pump(tester, backend: backend, models: models, enabled: true);

    await tester.tap(find.byKey(_offerKey));
    for (var i = 0; i < 5; i++) {
      await tester.pump();
    }

    expect(find.byKey(_offerKey), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('50%'), findsOneWidget);

    models.gate!.complete();
    await tester.pumpAndSettle();

    expect(find.byKey(_offerKey), findsNothing);
  });

  testWidgets('a failed download says so and the same button retries', (tester) async {
    final backend = _Backend();
    final models = _Models()..failDownload = true;
    await _pump(tester, backend: backend, models: models, enabled: true);

    await tester.tap(find.byKey(_offerKey));
    await tester.pumpAndSettle();

    expect(find.text('Model download failed'), findsOneWidget);
    expect(find.text('Try Again'), findsOneWidget);
    expect(find.byKey(_offerKey), findsOneWidget);

    models.failDownload = false;
    await tester.tap(find.byKey(_offerKey));
    await tester.pumpAndSettle();

    expect(models.downloads, ['local-sensevoice', 'local-sensevoice']);
    expect(find.byKey(_offerKey), findsNothing);
  });

  testWidgets('a failed activation report also stays retryable', (tester) async {
    final backend = _Backend()..failReport = true;
    final models = _Models(ready: {'local-sensevoice'});
    await _pump(tester, backend: backend, models: models, enabled: true);

    await tester.tap(find.byKey(_offerKey));
    await tester.pumpAndSettle();

    expect(find.text('Model download failed'), findsOneWidget);

    backend.failReport = false;
    await tester.tap(find.byKey(_offerKey));
    await tester.pumpAndSettle();

    expect(backend.reports, hasLength(2));
    expect(find.byKey(_offerKey), findsNothing);
  });

  testWidgets('a chain without the on-device model is an explicit choice and shows nothing', (tester) async {
    final backend = _Backend(
      asr: const RouteChain(primary: 'local-asr-system', fallbacks: ['local-whisper', 'siliconflow']),
    );
    await _pump(tester, backend: backend, models: _Models(), enabled: true);

    expect(find.byKey(_offerKey), findsNothing);
  });

  testWidgets('an activated cloud ASR already transcribes these recordings', (tester) async {
    final backend = _Backend(active: const {
      'asr': ['local-asr-system', 'siliconflow']
    });
    await _pump(tester, backend: backend, models: _Models(), enabled: true);

    expect(find.byKey(_offerKey), findsNothing);
  });

  testWidgets('an activated whisper with its file installed hides the offer too', (tester) async {
    final dir = _emptyModelsDir();
    File('${dir.path}/ggml-base.bin').writeAsBytesSync(const [1, 2, 3]);
    modelsRootOverrideForTesting = dir.path;
    final backend = _Backend(active: const {
      'asr': ['local-asr-system', 'local-whisper']
    });
    await _pump(tester, backend: backend, models: _Models(), enabled: true);
    await _letRealIOFinish(tester);

    expect(find.byKey(_offerKey), findsNothing);
  });

  testWidgets('an activated SenseVoice whose bytes are missing still offers the download', (tester) async {
    final backend = _Backend(active: const {
      'asr': ['local-asr-system', 'local-sensevoice']
    });
    await _pump(tester, backend: backend, models: _Models(), enabled: true);

    expect(find.byKey(_offerKey), findsOneWidget);
  });

  testWidgets('an activated and downloaded SenseVoice hides the offer', (tester) async {
    final backend = _Backend(active: const {
      'asr': ['local-asr-system', 'local-sensevoice']
    });
    await _pump(tester, backend: backend, models: _Models(ready: {'local-sensevoice'}), enabled: true);

    expect(find.byKey(_offerKey), findsNothing);
  });

  testWidgets('bare local-stt with no whisper file is not a route', (tester) async {
    modelsRootOverrideForTesting = _emptyModelsDir().path;
    final backend = _Backend(active: const {
      'asr': ['local-asr-system', 'local-stt']
    });
    await _pump(tester, backend: backend, models: _Models(), enabled: true);
    await _waitUntil(tester, () => find.byKey(_offerKey).evaluate().isNotEmpty);

    expect(find.byKey(_offerKey), findsOneWidget,
        reason: 'these recording paths skip the system recognizer, and local-stt has no model file');
  });

  testWidgets('legacy local-stt with an installed whisper file already transcribes', (tester) async {
    final dir = _emptyModelsDir();
    File('${dir.path}/ggml-tiny.bin').writeAsBytesSync(const [1, 2, 3]);
    modelsRootOverrideForTesting = dir.path;
    final backend = _Backend(active: const {
      'asr': ['local-asr-system', 'local-stt']
    });
    await _pump(tester, backend: backend, models: _Models(), enabled: true);
    await _waitUntil(tester, () => backend.activeReads > 0);
    await _letRealIOFinish(tester);

    expect(backend.activeReads, greaterThan(0));
    expect(find.byKey(_offerKey), findsNothing,
        reason: 'local-stt resolves the installed ggml whisper file, so nothing is missing');
  });

  testWidgets('a custom STT choice hides the offer', (tester) async {
    await SharedPreferencesUtil().saveCustomSttConfig(
      const CustomSttConfig(provider: SttProvider.deepgram, apiKey: 'key'),
    );
    final backend = _Backend();
    await _pump(tester, backend: backend, models: _Models(), enabled: true);

    expect(find.byKey(_offerKey), findsNothing);
  });

  testWidgets('a failed settings read hides the offer instead of guessing', (tester) async {
    final backend = _Backend()..failSettings = true;
    final models = _Models();
    await _pump(tester, backend: backend, models: models, enabled: true);

    expect(find.byKey(_offerKey), findsNothing);
    expect(backend.reports, isEmpty);
    expect(models.downloads, isEmpty);
  });
}
