import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/local_backend/model_bootstrap.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';
import 'package:omi/pages/onboarding/local/owner_voiceprint_step.dart';
import 'package:omi/ui/ui.dart';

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

class _Models {
  _Models({required this.diarReady, required this.kwsReady});

  bool diarReady;
  bool kwsReady;
  final List<String> downloads = [];
}

ModelBootstrap _bootstrap(_Models models) => ModelBootstrap(
      ready: (id, model) async => switch (id) {
        'local-diar' => models.diarReady,
        'local-kws' => models.kwsReady,
        _ => false,
      },
      download: (id, model, onProgress) async {
        models.downloads.add(id);
        onProgress(0.5);
        if (id == 'local-diar') models.diarReady = true;
        if (id == 'local-kws') models.kwsReady = true;
        onProgress(1);
        return 1;
      },
    );

ProviderApi _api() => ProviderApi(
      send: (method, path, body) async => http.Response(
        jsonEncode({'activated': true}),
        200,
        headers: const {'content-type': 'application/json'},
      ),
    );

OwnerVoiceprintController _controller(void Function(void Function(Uint8List))? onFeed) => OwnerVoiceprintController(
      startMic: (onPcm) async => onFeed?.call(onPcm),
      stopMic: () {},
      compute: (_) async => buildOwnerVoiceprint(
        embeddings: [
          Float32List.fromList([1, 0])
        ],
        sampleSeconds: 15,
      ),
    );

Widget _host(Widget child) => MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    );

Future<void> _pumpState(WidgetTester tester, OwnerVoiceprintStep step) async {
  await tester.pumpWidget(_host(step));
  await tester.pump();
  await tester.pump();
}

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  testWidgets('shows three prompts and finish is disabled until all recorded', (tester) async {
    void Function(Uint8List)? feed;
    final models = _Models(diarReady: true, kwsReady: true);
    final controller = OwnerVoiceprintController(
      startMic: (onPcm) async => feed = onPcm,
      stopMic: () {},
      compute: (_) async => buildOwnerVoiceprint(
        embeddings: [
          Float32List.fromList([1, 0])
        ],
        sampleSeconds: 15,
      ),
    );
    await tester.pumpWidget(_host(OwnerVoiceprintStep(
      controller: controller,
      modelReady: () async => true,
      bootstrap: _bootstrap(models),
      apiClient: _api(),
      onDone: () async {},
      onSkip: () {},
    )));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsOneWidget);
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).onPressed, isNull);
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
      feed!(Uint8List(16000 * 2 * 6));
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
    }
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).onPressed, isNotNull);
  });

  testWidgets('missing voiceprint model downloads only after the reader asks', (tester) async {
    final models = _Models(diarReady: false, kwsReady: true);
    await _pumpState(
      tester,
      OwnerVoiceprintStep(
        controller: _controller(null),
        bootstrap: _bootstrap(models),
        apiClient: _api(),
        onDone: () async {},
        onSkip: () {},
      ),
    );

    expect(find.byKey(const ValueKey('voiceprint_download_model')), findsOneWidget);
    expect(models.downloads, isEmpty, reason: 'opening the step must not start a download');
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('voiceprint_download_model')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(models.downloads, ['local-diar']);
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsOneWidget);
  });

  testWidgets('a failed activation stays retryable without showing prompts early', (tester) async {
    final models = _Models(diarReady: false, kwsReady: true);
    var reports = 0;
    final api = ProviderApi(
      send: (method, path, body) async {
        reports++;
        return http.Response(
          jsonEncode({'activated': reports > 1}),
          200,
          headers: const {'content-type': 'application/json'},
        );
      },
    );
    await _pumpState(
      tester,
      OwnerVoiceprintStep(
        controller: _controller(null),
        bootstrap: _bootstrap(models),
        apiClient: api,
        onDone: () async {},
        onSkip: () {},
      ),
    );

    await tester.tap(find.byKey(const ValueKey('voiceprint_download_model')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(models.downloads, ['local-diar']);
    expect(reports, 1);
    expect(find.byKey(const ValueKey('voiceprint_download_model')), findsOneWidget);
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsNothing,
        reason: 'a failed activation must not unlock the prompts');

    await tester.tap(find.byKey(const ValueKey('voiceprint_download_model')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(reports, 2);
    expect(models.downloads, ['local-diar'], reason: 'the retry reports the file already on disk');
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsOneWidget);
  });

  testWidgets('an in-flight wake probe preserves an existing enabled setting', (tester) async {
    SharedPreferences.setMockInitialValues({'kwsEnabled': true});
    await SharedPreferencesUtil.init();
    final root = Directory.systemTemp.createTempSync('voiceprint_wake_probe_test');
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _SupportPath(root.path);
    addTearDown(() async {
      await deleteOwnerVoiceprint();
      PathProviderPlatform.instance = previousPaths;
      root.deleteSync(recursive: true);
    });

    final wakeProbe = Completer<bool>();
    final bootstrap = ModelBootstrap(
      ready: (id, model) async {
        if (id == 'local-kws') return wakeProbe.future;
        return true;
      },
      download: (id, model, onProgress) async => 1,
    );
    void Function(Uint8List)? feed;
    await _pumpState(
      tester,
      OwnerVoiceprintStep(
        controller: _controller((onPcm) {
          feed = onPcm;
        }),
        bootstrap: bootstrap,
        apiClient: _api(),
        onDone: () async {},
        onSkip: () {},
      ),
    );
    await tester.pump();

    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
      feed!(Uint8List(16000 * 2 * 6));
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
    }

    await tester.tap(find.byKey(const ValueKey('voiceprint_finish')));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump();

    expect(SharedPreferencesUtil().kwsEnabled, isTrue,
        reason: 'an unfinished probe is not evidence that the prior setting is invalid');
    wakeProbe.complete(false);
    await tester.pump();
  });

  testWidgets('downloading the wake model does not turn wake on', (tester) async {
    final models = _Models(diarReady: true, kwsReady: false);
    await _pumpState(
      tester,
      OwnerVoiceprintStep(
        controller: _controller(null),
        bootstrap: _bootstrap(models),
        apiClient: _api(),
        onDone: () async {},
        onSkip: () {},
      ),
    );

    expect(find.byKey(const ValueKey('voiceprint_download_wake')), findsOneWidget);
    expect(find.byKey(const ValueKey('voiceprint_enable_wake')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('voiceprint_download_wake')));
    await tester.pump();
    await tester.pumpAndSettle();

    expect(models.downloads, ['local-kws']);
    final toggle = tester.widget<OmiSwitch>(find.byKey(const ValueKey('voiceprint_enable_wake')));
    expect(toggle.value, isFalse, reason: 'a model download is not consent to listen');
    expect(SharedPreferencesUtil().kwsEnabled, isFalse);
  });
}
