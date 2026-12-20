import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

ProviderApi _countingApi(void Function() onReport) => ProviderApi(
      send: (method, path, body) async {
        onReport();
        return http.Response(
          jsonEncode({'activated': true}),
          200,
          headers: const {'content-type': 'application/json'},
        );
      },
    );

Uint8List _pcm(int seconds) => Uint8List.fromList(List<int>.generate(16000 * 2 * seconds, (i) => (i % 254) + 1));

OwnerVoiceprint _fakeVoiceprint() => buildOwnerVoiceprint(
      embeddings: [
        Float32List.fromList([1, 0])
      ],
      sampleSeconds: 15,
    );

OwnerVoiceprintController _controllerWithFeed(
  void Function(void Function(Uint8List)) onFeed, {
  ComputeVoiceprint? compute,
}) =>
    OwnerVoiceprintController(
      startMic: (onPcm) async => onFeed(onPcm),
      stopMic: () {},
      compute: compute ?? (_) async => _fakeVoiceprint(),
    );

Widget _host(Widget child) => MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    );

Widget _hostEn(Widget child) => MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    );

Future<void> _pumpState(WidgetTester tester, OwnerVoiceprintStep step) async {
  await tester.pumpWidget(_host(step));
  await tester.pump();
  await tester.pump();
}

Future<void> _pumpStateEn(WidgetTester tester, OwnerVoiceprintStep step) async {
  await tester.pumpWidget(_hostEn(step));
  await tester.pump();
  await tester.pump();
}

OwnerVoiceprintStep _readyStep({
  required OwnerVoiceprintController controller,
  Future<void> Function()? onDone,
  VoidCallback? onSkip,
}) =>
    OwnerVoiceprintStep(
      controller: controller,
      modelReady: () async => true,
      bootstrap: _bootstrap(_Models(diarReady: true, kwsReady: true)),
      apiClient: _api(),
      onDone: onDone ?? () async {},
      onSkip: onSkip ?? () {},
    );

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
      feed!(_pcm(6));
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
        controller: _controllerWithFeed((_) {}),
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
        controller: _controllerWithFeed((_) {}),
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
        controller: _controllerWithFeed((onPcm) => feed = onPcm),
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
      feed!(_pcm(6));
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
        controller: _controllerWithFeed((_) {}),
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

  testWidgets('initial voiceprint probe keeps download disabled and unfired', (tester) async {
    final probe = Completer<bool>();
    final models = _Models(diarReady: false, kwsReady: true);
    await _pumpState(
      tester,
      OwnerVoiceprintStep(
        controller: _controllerWithFeed((_) {}),
        modelReady: () => probe.future,
        bootstrap: _bootstrap(models),
        apiClient: _api(),
        onDone: () async {},
        onSkip: () {},
      ),
    );

    final button = find.byKey(const ValueKey('voiceprint_download_model'));
    expect(button, findsOneWidget);
    expect(tester.widget<OmiButton>(button).onPressed, isNull,
        reason: 'download must be disabled while the first probe is in flight');
    await tester.tap(button);
    await tester.pump();
    expect(models.downloads, isEmpty, reason: 'an early tap must not start a download');

    probe.complete(false);
    await tester.pumpAndSettle();
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_download_model'))).onPressed, isNotNull,
        reason: 'download re-enables once the first probe reports not ready');
  });

  testWidgets('repeated taps download and activate only once', (tester) async {
    final models = _Models(diarReady: false, kwsReady: true);
    var reports = 0;
    var probes = 0;
    final readyProbe = Completer<bool>();
    await _pumpState(
      tester,
      OwnerVoiceprintStep(
        controller: _controllerWithFeed((_) {}),
        modelReady: () async {
          probes++;
          if (probes == 1) return false;
          return readyProbe.future;
        },
        bootstrap: _bootstrap(models),
        apiClient: _countingApi(() => reports++),
        onDone: () async {},
        onSkip: () {},
      ),
    );

    final button = find.byKey(const ValueKey('voiceprint_download_model'));
    await tester.tap(button);
    await tester.pump();
    expect(tester.widget<OmiButton>(button).onPressed, isNull,
        reason: 'download stays disabled through the post-download ready probe');
    await tester.tap(button);
    await tester.tap(button);
    await tester.pump();
    expect(models.downloads, ['local-diar']);

    readyProbe.complete(true);
    await tester.pumpAndSettle();
    expect(reports, 1, reason: 'repeated taps must not produce a second activation report');
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsOneWidget);
  });

  testWidgets('a late download result after the step is disposed does not setState', (tester) async {
    final models = _Models(diarReady: false, kwsReady: true);
    final downloadGate = Completer<int>();
    final bootstrap = ModelBootstrap(
      ready: (id, model) async => id == 'local-diar' ? models.diarReady : true,
      download: (id, model, onProgress) async {
        models.downloads.add(id);
        await downloadGate.future;
        models.diarReady = true;
        return 1;
      },
    );
    await _pumpState(
      tester,
      OwnerVoiceprintStep(
        controller: _controllerWithFeed((_) {}),
        bootstrap: bootstrap,
        apiClient: _api(),
        onDone: () async {},
        onSkip: () {},
      ),
    );
    await tester.tap(find.byKey(const ValueKey('voiceprint_download_model')));
    await tester.pump();
    await tester.pumpWidget(_host(const SizedBox.shrink()));
    downloadGate.complete(1);
    await tester.pumpAndSettle();
    expect(models.downloads, ['local-diar']);
  });

  testWidgets('repeated wake taps download and activate only once', (tester) async {
    final models = _Models(diarReady: true, kwsReady: false);
    var reports = 0;
    var kwsReadyCalls = 0;
    final readyProbe = Completer<bool>();
    final bootstrap = ModelBootstrap(
      ready: (id, model) async {
        if (id != 'local-kws') return true;
        kwsReadyCalls++;
        switch (kwsReadyCalls) {
          case 1:
            return false;
          case 2:
            return false;
          case 3:
            return true;
          default:
            return readyProbe.future;
        }
      },
      download: (id, model, onProgress) async {
        models.downloads.add(id);
        return 1;
      },
    );
    await _pumpState(
      tester,
      OwnerVoiceprintStep(
        controller: _controllerWithFeed((_) {}),
        bootstrap: bootstrap,
        apiClient: _countingApi(() => reports++),
        onDone: () async {},
        onSkip: () {},
      ),
    );

    final button = find.byKey(const ValueKey('voiceprint_download_wake'));
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pump();
    expect(tester.widget<OmiButton>(button).onPressed, isNull,
        reason: 'wake download stays disabled while its ready probe is pending');
    await tester.tap(button);
    await tester.pump();
    expect(models.downloads, ['local-kws']);

    readyProbe.complete(true);
    await tester.pumpAndSettle();
    expect(reports, 1, reason: 'repeated wake taps must not produce a second activation');
    expect(find.byKey(const ValueKey('voiceprint_enable_wake')), findsOneWidget);
  });

  testWidgets('another page downloading local-diar keeps this page disabled until it ends', (tester) async {
    final models = _Models(diarReady: false, kwsReady: true);
    final gate = Completer<void>();
    final bootstrap = ModelBootstrap(
      ready: (id, model) async => id == 'local-diar' ? models.diarReady : true,
      download: (id, model, onProgress) async {
        models.downloads.add(id);
        if (id == 'local-diar') {
          await gate.future;
          models.diarReady = true;
        }
        return 1;
      },
    );
    var reports = 0;
    final api = _countingApi(() => reports++);
    // Another page owns the download that is already running.
    final other = bootstrap.ensure(['local-diar'], apiClient: api);
    await tester.pumpWidget(_hostEn(const SizedBox.shrink()));
    await tester.pump();
    expect(bootstrap.current.value, 'local-diar', reason: 'the download is really in flight');

    await _pumpStateEn(
      tester,
      OwnerVoiceprintStep(
        bootstrap: bootstrap,
        apiClient: api,
        onDone: () async {},
        onSkip: () {},
      ),
    );

    final button = find.byKey(const ValueKey('voiceprint_download_model'));
    expect(button, findsOneWidget, reason: 'a partial file must not unlock recording');
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsNothing);
    expect(tester.widget<OmiButton>(button).onPressed, isNull);
    expect(find.byKey(const ValueKey('voiceprint_download_progress')), findsOneWidget);
    await tester.tap(button);
    await tester.pump();
    expect(models.downloads, ['local-diar'], reason: 're-entry must not start a second download');
    expect(reports, 0, reason: 're-entry must not duplicate the activation');

    // The other page's download ends: this page unlocks itself.
    gate.complete();
    await tester.pumpAndSettle();
    await other;
    expect(models.downloads, ['local-diar']);
    expect(reports, 1, reason: 'the download is activated once');
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsOneWidget);
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_record'))).onPressed, isNotNull);
  });

  // ---- recording / user-visible state ----

  testWidgets('a take with no input reports no speech and keeps the sentence', (tester) async {
    await _pumpStateEn(
      tester,
      _readyStep(controller: _controllerWithFeed((onPcm) {})),
    );
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pump();
    expect(find.byKey(const ValueKey('voiceprint_error')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_error'))).data, contains("Didn't catch that"));
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsOneWidget);
  });

  testWidgets('a short take reports the minimum instead of a generic error', (tester) async {
    void Function(Uint8List)? feed;
    await _pumpStateEn(
      tester,
      _readyStep(controller: _controllerWithFeed((onPcm) => feed = onPcm)),
    );
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pump();
    feed!(_pcm(3));
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_error'))).data,
        'Too short. Please speak for at least 5 seconds.');
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsOneWidget);
  });

  testWidgets('a failed start names the cause without a generic message', (tester) async {
    final controller = OwnerVoiceprintController(
      startMic: (_) async => throw StateError('hardware not ready'),
      stopMic: () {},
    );
    await _pumpStateEn(tester, _readyStep(controller: controller));
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_error'))).data, "Couldn't start recording.");
    expect(find.byKey(const ValueKey('voiceprint_prompt_0')), findsOneWidget);
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_take_progress'))).data, 'Recorded 0 of 3');
  });

  testWidgets('recording shows real whole-second progress and a usable take advances', (tester) async {
    void Function(Uint8List)? feed;
    await _pumpStateEn(
      tester,
      _readyStep(controller: _controllerWithFeed((onPcm) => feed = onPcm)),
    );
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_take_hint'))).data, '5 seconds - 15 seconds');
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pump();
    feed!(_pcm(6));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_record_progress'))).data, '6 seconds');
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_take_progress'))).data, 'Recorded 1 of 3');
    expect(find.byKey(const ValueKey('voiceprint_error')), findsNothing);
  });

  testWidgets('fifteen seconds end the take without a fourth sentence', (tester) async {
    void Function(Uint8List)? feed;
    await _pumpStateEn(
      tester,
      _readyStep(controller: _controllerWithFeed((onPcm) => feed = onPcm)),
    );
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pump();
    feed!(_pcm(20));
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_take_progress'))).data, 'Recorded 1 of 3');
    expect(find.byKey(const ValueKey('voiceprint_prompt_1')), findsOneWidget);
  });

  testWidgets('three takes show 3 of 3 and finish saves only when asked', (tester) async {
    final root = Directory.systemTemp.createTempSync('voiceprint_step_save_test');
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _SupportPath(root.path);
    addTearDown(() async {
      await deleteOwnerVoiceprint();
      PathProviderPlatform.instance = previousPaths;
      root.deleteSync(recursive: true);
    });
    void Function(Uint8List)? feed;
    var done = 0;
    final embedding = Completer<OwnerVoiceprint>();
    final controller = _controllerWithFeed((onPcm) => feed = onPcm, compute: (_) => embedding.future);
    await _pumpStateEn(
      tester,
      _readyStep(
        controller: controller,
        onDone: () async {
          done++;
        },
      ),
    );
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
      feed!(_pcm(6));
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
    }
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_take_progress'))).data, 'Recorded 3 of 3');
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_record'))).onPressed, isNull,
        reason: 'there is no fourth sentence');
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).onPressed, isNotNull);

    // The embedding lands in a real file: the whole finish runs in real
    // async, so the save is not measured by the test's fake clock.
    final finish = tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).onPressed!;
    Future<void>? saving;
    await tester.runAsync(() async {
      saving = Future<void>.sync(finish);
    });
    await tester.pump();
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_skip'))).onPressed, isNull,
        reason: 'a save in flight must not offer the skip');
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).onPressed, isNull,
        reason: 'the finish action stays busy while it saves');

    embedding.complete(_fakeVoiceprint());
    await tester.runAsync(() => saving!);
    await tester.pump();

    expect(find.byKey(const ValueKey('voiceprint_error')), findsNothing, reason: 'finish showed an error');
    expect(controller.error, isNull, reason: 'finish failed');
    expect(done, 1);
    expect(SharedPreferencesUtil().ownerVoiceprintRecorded, isTrue);
    final saved = root.listSync(recursive: true).where((e) => e.path.endsWith('owner.json'));
    expect(saved, isNotEmpty, reason: 'the embedding lands in the isolated temp store');
  });

  testWidgets('finishing saves even when the page is disposed during compute', (tester) async {
    final root = Directory.systemTemp.createTempSync('voiceprint_step_unmounted_test');
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _SupportPath(root.path);
    addTearDown(() async {
      await deleteOwnerVoiceprint();
      PathProviderPlatform.instance = previousPaths;
      root.deleteSync(recursive: true);
    });
    void Function(Uint8List)? feed;
    var done = 0;
    final embedding = Completer<OwnerVoiceprint>();
    final controller = _controllerWithFeed((onPcm) => feed = onPcm, compute: (_) => embedding.future);
    await _pumpStateEn(
      tester,
      _readyStep(
        controller: controller,
        onDone: () async {
          done++;
        },
      ),
    );
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
      feed!(_pcm(6));
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
    }
    await tester.tap(find.byKey(const ValueKey('voiceprint_enable_wake')));
    await tester.pump();
    expect(tester.widget<OmiSwitch>(find.byKey(const ValueKey('voiceprint_enable_wake'))).value, isTrue);

    final finish = tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).onPressed!;
    Future<void>? saving;
    await tester.runAsync(() async {
      saving = Future<void>.sync(finish);
    });
    // The reader leaves mid-compute. With a named controller the parent owns
    // it, so simulate the dispose that travels with the departing page.
    await tester.pumpWidget(_hostEn(const SizedBox.shrink()));
    controller.dispose();
    await tester.pump();

    embedding.complete(_fakeVoiceprint());
    await tester.runAsync(() => saving!);
    await tester.pump();

    expect(done, 0, reason: 'a disposed page must not navigate');
    expect(SharedPreferencesUtil().ownerVoiceprintRecorded, isTrue);
    expect(SharedPreferencesUtil().kwsEnabled, isTrue);
    final loaded = await tester.runAsync(loadOwnerVoiceprint);
    expect(loaded, isNotNull, reason: 'owner.json must stay readable');
  });

  testWidgets('a failed embedding keeps the takes and leaves finish retryable', (tester) async {
    final root = Directory.systemTemp.createTempSync('voiceprint_step_retry_test');
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _SupportPath(root.path);
    addTearDown(() async {
      await deleteOwnerVoiceprint();
      PathProviderPlatform.instance = previousPaths;
      root.deleteSync(recursive: true);
    });
    void Function(Uint8List)? feed;
    var done = 0;
    var computes = 0;
    final controller = _controllerWithFeed(
      (onPcm) => feed = onPcm,
      compute: (_) async {
        computes++;
        if (computes == 1) throw StateError('model weights unavailable at /secret/path');
        return _fakeVoiceprint();
      },
    );
    await _pumpStateEn(
      tester,
      _readyStep(
        controller: controller,
        onDone: () async {
          done++;
        },
      ),
    );
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
      feed!(_pcm(6));
      await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
      await tester.pump();
    }
    await tester.tap(find.byKey(const ValueKey('voiceprint_finish')));
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_error'))).data, 'Processing Failed');
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).label, 'Try Again');
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).onPressed, isNotNull,
        reason: 'a failed compute must leave the finish action retryable');
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_take_progress'))).data, 'Recorded 3 of 3');
    expect(controller.samples, hasLength(3), reason: 'the three takes survive a failed compute');

    final retry = tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).onPressed!;
    await tester.runAsync(() async {
      await retry();
    });
    await tester.pump();
    expect(computes, 2, reason: 'the retry recomputes');
    expect(done, 1, reason: 'a successful retry completes the step');
    expect(controller.error, isNull);
    expect(tester.widget<OmiButton>(find.byKey(const ValueKey('voiceprint_finish'))).label, 'Finish');
    expect(SharedPreferencesUtil().ownerVoiceprintRecorded, isTrue);
  });

  testWidgets('the production step asks for consent before it touches the microphone', (tester) async {
    const permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
    var permissionCalls = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(permissions, (call) async {
      permissionCalls++;
      switch (call.method) {
        case 'checkPermissionStatus':
          return 0; // denied
        case 'requestPermissions':
          return {7: 0}; // the microphone is refused
      }
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(permissions, null));
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await _pumpStateEn(
      tester,
      OwnerVoiceprintStep(
        modelReady: () async => true,
        bootstrap: _bootstrap(_Models(diarReady: true, kwsReady: true)),
        apiClient: _api(),
        onDone: () async {},
        onSkip: () {},
      ),
    );
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_source'))).data, 'Phone mic');

    // The first ask is the sensitive consent, and it is refused.
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pump();
    expect(find.byKey(const Key('sensitive_consent_checkbox')), findsOneWidget);
    expect(find.byKey(const Key('sensitive_consent_decline')), findsOneWidget);
    expect(find.byKey(const Key('sensitive_consent_agree')), findsOneWidget);
    expect(permissionCalls, 0, reason: 'the microphone is not touched before the consent');

    await tester.tap(find.byKey(const Key('sensitive_consent_decline')));
    await tester.pump();
    expect(permissionCalls, 0, reason: 'a refused consent never opens the microphone');
    expect(find.byKey(const ValueKey('voiceprint_error')), findsNothing);

    // The reader asks again and agrees; the microphone refuses.
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pump();
    // The consent text scrolls: bring the checkbox into the view before tapping it.
    await tester.ensureVisible(find.byKey(const Key('sensitive_consent_checkbox')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('sensitive_consent_checkbox')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('sensitive_consent_agree')));
    for (var i = 0; i < 10 && find.byKey(const ValueKey('voiceprint_error')).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(permissionCalls, greaterThan(0), reason: 'the microphone is asked only after the consent');
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_error'))).data,
        'Microphone permission is required for recording.');
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_take_progress'))).data, 'Recorded 0 of 3');
  });

  testWidgets('backgrounding drops the take in progress and counts nothing', (tester) async {
    void Function(Uint8List)? feed;
    final controller = _controllerWithFeed((onPcm) => feed = onPcm);
    await _pumpStateEn(tester, _readyStep(controller: controller));
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pump();
    feed!(_pcm(6));
    await tester.pump();

    // A permission dialog only makes the app inactive.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(controller.recording, isTrue, reason: 'an inactive app is not a background');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(controller.recording, isFalse, reason: 'the background drops the take');
    expect(controller.samples, isEmpty, reason: 'the dropped take is not counted');
    expect(find.byKey(const ValueKey('voiceprint_error')), findsNothing, reason: 'a dropped take is not an error');
    expect(tester.widget<Text>(find.byKey(const ValueKey('voiceprint_take_progress'))).data, 'Recorded 0 of 3');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('skipping drops the take in progress and counts nothing', (tester) async {
    void Function(Uint8List)? feed;
    var skipped = 0;
    final controller = _controllerWithFeed((onPcm) => feed = onPcm);
    await _pumpStateEn(tester, _readyStep(controller: controller, onSkip: () => skipped++));
    await tester.tap(find.byKey(const ValueKey('voiceprint_record')));
    await tester.pump();
    feed!(_pcm(6));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('voiceprint_skip')));
    await tester.pump();
    expect(skipped, 1);
    expect(controller.recording, isFalse, reason: 'the skip drops the take');
    expect(controller.samples, isEmpty, reason: 'the dropped take is not counted');
  });
}
