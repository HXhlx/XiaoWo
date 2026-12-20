import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/settings/provider_guide.dart';
import 'package:omi/pages/settings/transcription/transcription_fields.dart';
import 'package:omi/pages/settings/provider_llm_picker.dart';
import 'package:omi/ui/ui.dart';

const String kEdgeLight = 'edge-llama-qwen3.5-0.8b-q4_k_m';
const String kCactusLight = 'cactus-qwen3.5-0.8b-int4';
const String kEdgeStandard = 'edge-llama-qwen3.5-2b-q4_k_m';
const String kCactusStandard = 'cactus-qwen3.5-2b-int4';
const List<String> kModels = [kEdgeLight, kCactusLight, kEdgeStandard, kCactusStandard];
const String kCloudModel = 'MiniMax-M3.1-Flash';

ProviderChannel _localLlmChannel() => const ProviderChannel(
      id: 'local-llm',
      label: 'Local LLM',
      capabilities: ['llm'],
      staticModels: {'llm': kModels},
      requiresKey: false,
      requiresModel: true,
      discoverable: false,
    );

ProviderChannel _cloudChannel({
  String id = 'minimax',
  String label = 'MiniMax',
  List<String> models = const [kCloudModel],
}) =>
    ProviderChannel(
      id: id,
      label: label,
      capabilities: const ['llm'],
      staticModels: {'llm': models},
      requiresKey: true,
      discoverable: false,
    );

ProviderSettings _settings({
  Map<String, String> localSelected = const {},
  Map<String, RouteChain> routing = const {'llm': RouteChain()},
  List<ProviderAccount> extraAccounts = const [],
}) =>
    ProviderSettings(
      version: 1,
      accounts: [
        ProviderAccount(id: 'local-llm', selectedModels: localSelected),
        ...extraAccounts,
      ],
      routing: routing,
    );

class _Harness {
  _Harness({
    ProviderSettings? settings,
    List<ProviderChannel>? catalog,
    this.active = const ['local-llm'],
    Map<String, bool> ready = const {},
  })  : settings = settings ?? _settings(),
        catalog = catalog ?? [_localLlmChannel(), _cloudChannel()],
        ready = Map<String, bool>.of(ready);

  ProviderSettings settings;
  List<ProviderChannel> catalog;
  List<String> active;
  final Map<String, bool> ready;
  Future<void> Function(String id, ValueChanged<double> onProgress)? onEnableLocalImpl;
  Future<void> Function(String providerId, String key, String modelId)? onEnableCloudImpl;
  bool Function()? onCancelDownloadImpl;

  final List<String> enabledLocal = [];
  final List<List<String>> enabledCloud = [];
  final List<String> readyChecks = [];
  int continues = 0;
  int skips = 0;
  int cancels = 0;

  bool onCancelDownload() {
    cancels++;
    return onCancelDownloadImpl?.call() ?? false;
  }

  Future<bool> isReady(String id) async {
    readyChecks.add(id);
    return ready[id] ?? false;
  }

  Future<void> onEnableLocal(String id, ValueChanged<double> onProgress) async {
    enabledLocal.add(id);
    final impl = onEnableLocalImpl;
    if (impl != null) await impl(id, onProgress);
  }

  Future<void> onEnableCloud(String providerId, String key, String modelId) async {
    enabledCloud.add([providerId, key, modelId]);
    final impl = onEnableCloudImpl;
    if (impl != null) await impl(providerId, key, modelId);
  }

  Widget app({
    Locale locale = const Locale('en'),
    TextScaler? textScaler = TextScaler.noScaling,
  }) =>
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: locale,
        builder: (context, child) => textScaler == null
            ? child!
            : MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: textScaler),
                child: child!,
              ),
        home: ProviderGuide(
          settings: settings,
          catalog: catalog,
          activeLlmIds: active,
          isReady: isReady,
          onEnableLocal: onEnableLocal,
          onEnableCloud: onEnableCloud,
          onCancelDownload: onCancelDownloadImpl == null ? null : onCancelDownload,
          onContinue: () => continues++,
          onSkip: () => skips++,
        ),
      );
}

Future<void> _pumpGuide(
  WidgetTester tester,
  _Harness h, {
  Size size = const Size(390, 844),
  Locale locale = const Locale('en'),
  TextScaler? textScaler = TextScaler.noScaling,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(h.app(locale: locale, textScaler: textScaler));
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

AppLocalizations _l10n(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byKey(const ValueKey('provider_guide'))));

Future<void> _openPicker(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('provider_guide_change')));
  await _settleSheet(tester);
}

// The sheet has its own entrance animation; step it explicitly instead of
// pumpAndSettle (the picker's parent host can keep an indeterminate frame).
Future<void> _settleSheet(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _pick(WidgetTester tester, {required bool light, required bool cactus}) async {
  await _openPicker(tester);
  if (!light) {
    final standard = find.byKey(const ValueKey('provider_llm_standard'));
    await tester.ensureVisible(standard);
    await tester.tap(standard);
    await tester.pump();
  }
  // The picker remembers a non-default engine in its Advanced section; pick
  // the requested engine explicitly whenever that section is already open.
  final edgeOption = find.byKey(const ValueKey('provider_llm_edge'));
  if (cactus) {
    if (edgeOption.evaluate().isEmpty) {
      final toggle = find.byKey(const ValueKey('provider_llm_advanced'));
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pump();
    }
    final cactusOption = find.byKey(const ValueKey('provider_llm_cactus'));
    await tester.ensureVisible(cactusOption);
    await tester.tap(cactusOption);
    await tester.pump();
  } else if (edgeOption.evaluate().isNotEmpty) {
    await tester.ensureVisible(edgeOption);
    await tester.tap(edgeOption);
    await tester.pump();
  }
  final confirm = find.byKey(const ValueKey('provider_llm_confirm'));
  await tester.ensureVisible(confirm);
  await tester.tap(confirm);
  await _settleSheet(tester);
}

// The picker sheet is a real showOmiSheet route; close it with its own
// OmiCloseButton instead of tapping a barrier coordinate.
Future<void> _closeSheet(WidgetTester tester) async {
  await tester.tap(find.byType(OmiCloseButton).last);
  await _settleSheet(tester);
}

void main() {
  testWidgets('first run preselects the light Edge model and writes nothing', (tester) async {
    final h = _Harness();
    await _pumpGuide(tester, h);

    expect(find.byKey(const ValueKey('provider_guide')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_guide_local')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_guide_cloud')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_cards_continue')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsOneWidget);

    final context = tester.element(find.byKey(const ValueKey('provider_guide')));
    final l10n = _l10n(tester);
    expect(find.text(localLlmLabel(context, kEdgeLight)), findsOneWidget);
    expect(find.text(providerDownloadSize(532517120)), findsOneWidget);
    expect(find.text('${l10n.providerGuideDownload} · ${providerDownloadSize(532517120)}'), findsOneWidget);

    // One merged announcement per radio row: title and hint are read once,
    // with the right checked state. (Tap/enabled semantics land with the view
    // author's outer-onTap fix; see R/checks.md.)
    final semantics = tester.ensureSemantics();
    await tester.pump();
    expect(
      tester.getSemantics(find.byKey(const ValueKey('provider_guide_local'))),
      isSemantics(
        label: '${l10n.providerGuideLocal}. ${l10n.providerGuideLocalHint}',
        hasCheckedState: true,
        isChecked: true,
        isInMutuallyExclusiveGroup: true,
        hasTapAction: true,
        hasEnabledState: true,
        isEnabled: true,
      ),
    );
    expect(
      tester.getSemantics(find.byKey(const ValueKey('provider_guide_cloud'))),
      isSemantics(
        label: l10n.providerGuideCloud,
        hasCheckedState: true,
        isChecked: false,
        isInMutuallyExclusiveGroup: true,
        hasTapAction: true,
        hasEnabledState: true,
        isEnabled: true,
      ),
    );
    semantics.dispose();

    expect(h.enabledLocal, isEmpty);
    expect(h.enabledCloud, isEmpty);
    expect(h.continues, 0);
    expect(h.skips, 0);
  });

  testWidgets('the picker offers four models plus advanced and closing it changes nothing', (tester) async {
    final h = _Harness();
    await _pumpGuide(tester, h);

    await _openPicker(tester);
    expect(find.byKey(const ValueKey('provider_llm_light')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_llm_standard')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_llm_advanced')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_llm_confirm')), findsOneWidget);

    // The size radios announce their own state once, without the inner
    // InkWell being read a second time.
    final semantics = tester.ensureSemantics();
    await tester.pump();
    final l10n = _l10n(tester);
    expect(
      tester.getSemantics(find.byKey(const ValueKey('provider_llm_light'))),
      isSemantics(
        label: '${l10n.providerModelLight}\u00A00.8B. ${providerDownloadSize(532517120)}',
        hasCheckedState: true,
        isChecked: true,
        isInMutuallyExclusiveGroup: true,
        hasTapAction: true,
        hasEnabledState: true,
        isEnabled: true,
      ),
    );
    expect(
      tester.getSemantics(find.byKey(const ValueKey('provider_llm_standard'))),
      isSemantics(
        label:
            '${l10n.providerModelStandard}\u00A02B. ${providerDownloadSize(1280835840)}. ${l10n.providerModelMoreMemory}',
        hasCheckedState: true,
        isChecked: false,
        isInMutuallyExclusiveGroup: true,
        hasTapAction: true,
        hasEnabledState: true,
        isEnabled: true,
      ),
    );
    semantics.dispose();

    // Engine choices stay behind Advanced for the default engine.
    expect(find.byKey(const ValueKey('provider_llm_cactus')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('provider_llm_advanced')));
    await tester.pump();
    expect(find.byKey(const ValueKey('provider_llm_edge')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_llm_cactus')), findsOneWidget);

    // Close without confirming: the preselection and the callbacks stay put.
    await _closeSheet(tester);
    expect(find.byKey(const ValueKey('provider_llm_confirm')), findsNothing);
    final context = tester.element(find.byKey(const ValueKey('provider_guide')));
    expect(find.text(localLlmLabel(context, kEdgeLight)), findsOneWidget);
    expect(h.enabledLocal, isEmpty);
    expect(h.readyChecks, [kEdgeLight]);
  });

  testWidgets('explicit picks update the label, engine and decimal size without writing', (tester) async {
    final h = _Harness();
    await _pumpGuide(tester, h);

    await _pick(tester, light: true, cactus: true);
    var context = tester.element(find.byKey(const ValueKey('provider_guide')));
    expect(find.text(localLlmLabel(context, kCactusLight)), findsOneWidget);
    expect(find.textContaining('Cactus'), findsWidgets);
    expect(find.text(providerDownloadSize(572752875)), findsOneWidget);
    expect(find.text('573 MB'), findsOneWidget);

    await _pick(tester, light: false, cactus: false);
    context = tester.element(find.byKey(const ValueKey('provider_guide')));
    expect(find.text(localLlmLabel(context, kEdgeStandard)), findsOneWidget);
    expect(find.text(providerDownloadSize(1280835840)), findsOneWidget);
    expect(find.text('1.28 GB'), findsOneWidget);

    await _pick(tester, light: false, cactus: true);
    context = tester.element(find.byKey(const ValueKey('provider_guide')));
    expect(find.text(localLlmLabel(context, kCactusStandard)), findsOneWidget);
    expect(find.text(providerDownloadSize(1327893436)), findsOneWidget);
    expect(find.text('1.33 GB'), findsOneWidget);

    expect(h.enabledLocal, isEmpty, reason: 'picking is a draft, not a save');
    expect(h.enabledCloud, isEmpty);
    expect(h.continues, 0);
  });

  testWidgets('skipping never downloads or enables anything', (tester) async {
    final h = _Harness();
    await _pumpGuide(tester, h);

    await tester.tap(find.byKey(const ValueKey('provider_cards_skip')));
    await tester.pumpAndSettle();

    expect(h.skips, 1);
    expect(h.enabledLocal, isEmpty);
    expect(h.enabledCloud, isEmpty);
    expect(h.continues, 0);
  });

  testWidgets('skipping after a model change still downloads nothing', (tester) async {
    final h = _Harness();
    await _pumpGuide(tester, h);

    await _pick(tester, light: false, cactus: false);
    await tester.tap(find.byKey(const ValueKey('provider_cards_skip')));
    await tester.pumpAndSettle();

    expect(h.skips, 1);
    expect(h.enabledLocal, isEmpty);
    expect(h.enabledCloud, isEmpty);
  });

  testWidgets('the main action enables the selected model once and shows real progress', (tester) async {
    final h = _Harness();
    final gate = Completer<void>();
    var progressSeen = 0.0;
    h.onEnableLocalImpl = (id, onProgress) async {
      onProgress(0.42);
      await gate.future;
    };
    await _pumpGuide(tester, h);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pump();
    await tester.pump();

    expect(h.enabledLocal, [kEdgeLight]);
    expect(find.byKey(const ValueKey('provider_models_progress')), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(find.byKey(const ValueKey('provider_models_progress')));
    expect(bar.value, closeTo(0.42, 0.001));
    progressSeen = bar.value!;
    expect(progressSeen, closeTo(0.42, 0.001));

    // A second tap while the first submission runs must not start another one.
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')), warnIfMissed: false);
    await tester.pump();
    expect(h.enabledLocal, hasLength(1));

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_models_progress')), findsNothing);
    expect(h.enabledLocal, hasLength(1));
  });

  testWidgets('a failed enable stays on the page and a retry can succeed', (tester) async {
    final h = _Harness();
    var calls = 0;
    h.onEnableLocalImpl = (id, onProgress) async {
      calls++;
      if (calls == 1) throw StateError('download failed');
    };
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();

    expect(h.continues, 0, reason: 'a failed enable must not move on');
    expect(find.text(l10n.providerModelDownloadFailed), findsOneWidget);
    expect(find.text(l10n.somethingWentWrong), findsNothing);
    expect(find.text(l10n.retry), findsOneWidget);
    final retry = find.byKey(const ValueKey('provider_cards_continue'));
    expect(retry, findsOneWidget);

    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(h.enabledLocal, hasLength(2));
    expect(find.text(l10n.providerGuideReady), findsOneWidget);
    expect(h.continues, 0);
  });

  testWidgets('a save failure after a finished download uses the save wording', (tester) async {
    final h = _Harness();
    h.onEnableLocalImpl = (id, onProgress) async {
      onProgress(1);
      throw StateError('save failed');
    };
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();

    expect(h.continues, 0);
    expect(find.text(l10n.providerSaveFailed), findsOneWidget);
    expect(find.text(l10n.providerModelDownloadFailed), findsNothing);
    expect(find.text(l10n.providerGuideReady), findsNothing);
    expect(find.byKey(const ValueKey('provider_cards_continue')), findsOneWidget);
  });

  testWidgets('success shows the enabled state and Continue moves on once', (tester) async {
    final h = _Harness();
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();

    expect(h.enabledLocal, [kEdgeLight]);
    expect(find.text(l10n.providerGuideReady), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsNothing);
    expect(find.text(l10n.continueButton), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    expect(h.continues, 1);
  });

  testWidgets('cancelling a local download stays put and ignores a late success', (tester) async {
    final h = _Harness();
    final gates = <Completer<void>>[];
    h.onEnableLocalImpl = (id, onProgress) async {
      onProgress(0.3);
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
    };
    h.onCancelDownloadImpl = () => true;
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const ValueKey('provider_guide_cancel_download')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('provider_guide_cancel_download')));
    await tester.pump();

    expect(h.cancels, 1);
    expect(find.byKey(const ValueKey('provider_guide_cancel_download')), findsNothing);
    expect(find.byKey(const ValueKey('provider_models_progress')), findsNothing);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsOneWidget);
    expect(find.text(l10n.providerGuideReady), findsNothing);
    expect(h.continues, 0);

    // The cancelled round finishing later must not activate or move on.
    gates.single.complete();
    await tester.pumpAndSettle();
    expect(find.text(l10n.providerGuideReady), findsNothing);
    expect(h.continues, 0);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('provider_cards_skip')));
    await tester.pumpAndSettle();
    expect(h.skips, 1);
  });

  testWidgets('a refused cancel keeps the download running and then succeeds', (tester) async {
    final h = _Harness();
    final gate = Completer<void>();
    h.onEnableLocalImpl = (id, onProgress) async {
      onProgress(0.2);
      await gate.future;
    };
    h.onCancelDownloadImpl = () => false;
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('provider_guide_cancel_download')));
    await tester.pump();

    expect(h.cancels, 1);
    // Not cancelled silently: the round keeps running, and Set Up Later stays
    // on screen but disabled until the in-flight round settles.
    expect(find.byKey(const ValueKey('provider_guide_cancel_download')), findsNothing);
    final disabledSkip = find.byKey(const ValueKey('provider_cards_skip'));
    expect(disabledSkip, findsOneWidget);
    expect(tester.widget<OmiButton>(disabledSkip).onPressed, isNull);
    expect(find.byKey(const ValueKey('provider_models_progress')), findsOneWidget);
    expect(h.enabledLocal, hasLength(1));

    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text(l10n.providerGuideReady), findsOneWidget);
    expect(h.enabledLocal, hasLength(1));
  });

  testWidgets('after a cancel the same model can be started again and finish', (tester) async {
    final h = _Harness();
    final gates = <Completer<void>>[];
    h.onEnableLocalImpl = (id, onProgress) async {
      onProgress(0.4);
      final gate = Completer<void>();
      gates.add(gate);
      await gate.future;
    };
    h.onCancelDownloadImpl = () => true;
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pump();
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('provider_guide_cancel_download')));
    await tester.pump();

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pump();
    await tester.pump();
    expect(h.enabledLocal, [kEdgeLight, kEdgeLight]);
    expect(gates, hasLength(2));

    // The first, cancelled round may finish late; the second round owns the screen.
    gates[0].complete();
    await tester.pump();
    expect(find.text(l10n.providerGuideReady), findsNothing);
    expect(find.byKey(const ValueKey('provider_models_progress')), findsOneWidget);

    gates[1].complete();
    await tester.pumpAndSettle();
    expect(find.text(l10n.providerGuideReady), findsOneWidget);
    expect(h.continues, 0);
  });

  testWidgets('the save step after a finished download is not cancellable', (tester) async {
    final h = _Harness();
    final gate = Completer<void>();
    h.onEnableLocalImpl = (id, onProgress) async {
      onProgress(1);
      await gate.future;
    };
    h.onCancelDownloadImpl = () => true;
    await _pumpGuide(tester, h);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('provider_models_progress')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_guide_cancel_download')), findsNothing);
    final disabledSkip = find.byKey(const ValueKey('provider_cards_skip'));
    expect(disabledSkip, findsOneWidget);
    expect(tester.widget<OmiButton>(disabledSkip).onPressed, isNull);
    expect(h.cancels, 0);

    gate.complete();
    await tester.pumpAndSettle();
    expect(h.cancels, 0);
  });

  testWidgets('a late result after the guide is left does not continue or apply', (tester) async {
    final h = _Harness();
    final gate = Completer<void>();
    h.onEnableLocalImpl = (id, onProgress) => gate.future;
    await _pumpGuide(tester, h);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pump();
    expect(h.enabledLocal, hasLength(1));

    // The host navigates away while the enable future is still pending.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    gate.complete();
    await tester.pumpAndSettle();
    expect(h.continues, 0, reason: 'a late completion must not move on');
    expect(tester.takeException(), isNull);
  });

  testWidgets('active route with a missing model file is not shown as enabled', (tester) async {
    final h = _Harness(
      settings: _settings(routing: const {'llm': RouteChain(primary: 'local-llm')}),
      active: const ['local-llm'],
      ready: const {kEdgeLight: false},
    );
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    expect(h.readyChecks, contains(kEdgeLight));
    expect(find.text(l10n.providerGuideReady), findsNothing);
    expect(find.text(l10n.providerSetupHint), findsOneWidget);
    expect(find.text(l10n.retry), findsNothing);
    expect(find.text('${l10n.providerGuideDownload} · ${providerDownloadSize(532517120)}'), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsOneWidget);
    expect(h.enabledLocal, isEmpty);
    expect(h.continues, 0);
  });

  testWidgets('active route with its model on disk is restored as enabled', (tester) async {
    final h = _Harness(
      settings: _settings(routing: const {'llm': RouteChain(primary: 'local-llm')}),
      active: const ['local-llm'],
      ready: const {kEdgeLight: true},
    );
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    expect(find.text(l10n.providerGuideReady), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsNothing);
    expect(find.text(l10n.continueButton), findsOneWidget);
    expect(h.enabledLocal, isEmpty, reason: 'restoring does not re-enable or download');
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    expect(h.continues, 1);
  });

  testWidgets('switching away from a downloaded model refreshes readiness and re-probes', (tester) async {
    final h = _Harness(
      settings: _settings(routing: const {'llm': RouteChain(primary: 'local-llm')}),
      active: const ['local-llm'],
      ready: const {kEdgeLight: true, kCactusLight: false},
    );
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);
    expect(find.text(l10n.providerGuideReady), findsOneWidget);

    await _pick(tester, light: true, cactus: true);
    expect(h.readyChecks, contains(kCactusLight));
    expect(find.text(l10n.providerGuideReady), findsNothing);
    expect(find.text('${l10n.providerGuideDownload} · ${providerDownloadSize(572752875)}'), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsOneWidget);
    expect(h.enabledLocal, isEmpty);
    expect(h.enabledCloud, isEmpty);
  });

  testWidgets('an existing cloud route is restored, probes nothing and preserves its provider', (tester) async {
    final h = _Harness(
      settings: _settings(
        routing: const {'llm': RouteChain(primary: 'minimax')},
        extraAccounts: [
          const ProviderAccount(id: 'minimax', selectedModels: {'llm': kCloudModel}),
        ],
      ),
      active: const ['local-llm', 'minimax'],
    );
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    expect(h.readyChecks, isEmpty);
    expect(find.text('${l10n.providerGuideReady} · MiniMax'), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_cards_skip')), findsNothing);
    expect(find.text(l10n.continueButton), findsOneWidget);
    expect(h.enabledCloud, isEmpty);
    expect(h.enabledLocal, isEmpty);
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    expect(h.continues, 1);
  });

  testWidgets('cloud setup requires a key for an inactive provider and passes the draft once', (tester) async {
    final h = _Harness();
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.providerGuideCloudHint), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_guide_cloud_key')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_guide_cloud_provider')), findsOneWidget);
    expect(find.byKey(const ValueKey('provider_guide_cloud_model')), findsOneWidget);
    final field = tester.widget<TextField>(find.byKey(const ValueKey('provider_guide_cloud_key')));
    expect(field.obscureText, isTrue);
    expect(field.enableSuggestions, isFalse);

    // No key yet: the confirm explains the missing key and enables nothing.
    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud_confirm')));
    await tester.pumpAndSettle();
    expect(h.enabledCloud, isEmpty);
    expect(find.text(l10n.providerApiKeyHint), findsWidgets);

    await tester.enterText(find.byKey(const ValueKey('provider_guide_cloud_key')), 'fixture-key');
    await tester.pump();

    // A dirty edit sheet guards its close X: Keep Editing keeps the draft.
    await tester.tap(find.byType(OmiCloseButton).last);
    await tester.pumpAndSettle();
    expect(find.text(l10n.discardChangesTitle), findsOneWidget);
    await tester.tap(find.text(l10n.keepEditing));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_guide_cloud_confirm')), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('provider_guide_cloud_key'))).controller!.text,
      'fixture-key',
    );
    expect(h.enabledCloud, isEmpty);

    // While the request is in flight, back is blocked with no discard prompt
    // and a second tap cannot submit again.
    final gate = Completer<void>();
    h.onEnableCloudImpl = (providerId, key, modelId) async {
      await gate.future;
    };
    final confirm = find.byKey(const ValueKey('provider_guide_cloud_confirm'));
    await tester.tap(confirm);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(confirm, findsOneWidget);
    expect(find.text(l10n.discardChangesTitle), findsNothing);
    expect(h.enabledCloud, hasLength(1));
    expect(h.continues, 0);

    await tester.tap(confirm, warnIfMissed: false);
    await tester.pump();
    expect(h.enabledCloud, hasLength(1));

    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(confirm, findsOneWidget);
    expect(find.text(l10n.discardChangesTitle), findsNothing);
    expect(h.enabledCloud, hasLength(1));
    expect(h.continues, 0);

    gate.complete();
    await tester.pumpAndSettle();

    expect(h.enabledCloud, [
      ['minimax', 'fixture-key', ''],
    ]);
    expect(find.byKey(const ValueKey('provider_guide_cloud_key')), findsNothing);
    expect(find.text('${l10n.providerGuideReady} · MiniMax'), findsOneWidget);
    expect(h.continues, 0);
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    expect(h.continues, 1);
    // The guide never stores the key in the settings document.
    expect(h.settings.toJson().toString(), isNot(contains('fixture-key')));
  });

  testWidgets('an already activated cloud provider reuses its key and switching providers clears it', (tester) async {
    final h = _Harness(
      catalog: [
        _localLlmChannel(),
        _cloudChannel(),
        _cloudChannel(id: 'modelscope', label: 'ModelScope', models: const ['DeepSeek-V4']),
        _cloudChannel(id: 'deepseek', label: 'DeepSeek Cloud', models: const ['deepseek-v4']),
      ],
      // ModelScope is listed before MiniMax on purpose: the saved primary
      // route must win over whichever active provider comes first.
      active: const ['local-llm', 'modelscope', 'minimax'],
      settings: _settings(
        routing: const {'llm': RouteChain(primary: 'minimax')},
        extraAccounts: [
          const ProviderAccount(id: 'minimax', selectedModels: {'llm': kCloudModel}),
        ],
      ),
    );
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    // The cloud route is already selected, so tapping it opens its editor
    // directly; do not tap the guide's primary button again.
    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud')));
    await tester.pumpAndSettle();

    // The current cloud primary (MiniMax) is preselected, not the first active
    // provider in the list; it is active, so no key field and its model stays.
    final providerDropdown = find.byKey(const ValueKey('provider_guide_cloud_provider'));
    expect(tester.widget<TranscriptionDropdown<String>>(providerDropdown).value, 'minimax');
    expect(find.byKey(const ValueKey('provider_guide_cloud_key')), findsNothing);
    expect(find.text(l10n.providerKeySaved), findsOneWidget);
    expect(
      tester.widget<TranscriptionDropdown<String>>(find.byKey(const ValueKey('provider_guide_cloud_model'))).value,
      kCloudModel,
    );

    // Another activated provider keeps reusing its key; the draft key stays
    // empty when moving between activated channels.
    await tester.ensureVisible(providerDropdown);
    await tester.tap(providerDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('ModelScope').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_guide_cloud_key')), findsNothing);
    expect(find.text(l10n.providerKeySaved), findsOneWidget);

    // A third, inactive provider asks for its own key.
    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud_provider')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('DeepSeek Cloud').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_guide_cloud_key')), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byKey(const ValueKey('provider_guide_cloud_key'))).controller!.text,
      isEmpty,
    );
    await tester.enterText(find.byKey(const ValueKey('provider_guide_cloud_key')), 'fixture-scope');

    // Switching back to the saved provider is allowed and clears the draft key.
    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud_provider')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('MiniMax').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_guide_cloud_key')), findsNothing);
    expect(find.text(l10n.providerKeySaved), findsOneWidget);

    final confirm = find.byKey(const ValueKey('provider_guide_cloud_confirm'));
    await tester.ensureVisible(confirm);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(h.enabledCloud, [
      ['minimax', '', kCloudModel]
    ]);
  });

  testWidgets('a cloud failure keeps the form and a retry can succeed', (tester) async {
    final h = _Harness();
    var calls = 0;
    h.onEnableCloudImpl = (p, k, m) async {
      calls++;
      if (calls == 1) throw StateError('bad key');
    };
    await _pumpGuide(tester, h);
    final l10n = _l10n(tester);

    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('provider_guide_cloud_key')), 'fixture-bad');
    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud_confirm')));
    await tester.pumpAndSettle();

    expect(h.continues, 0);
    expect(h.enabledCloud, hasLength(1));
    expect(find.byKey(const ValueKey('provider_guide_cloud_confirm')), findsOneWidget);
    expect(find.text(l10n.providerSaveFailed), findsOneWidget);
    // The typed key stays for the retry.
    final field = tester.widget<TextField>(find.byKey(const ValueKey('provider_guide_cloud_key')));
    expect(field.controller!.text, 'fixture-bad');

    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud_confirm')));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.byKey(const ValueKey('provider_guide_cloud_confirm')), findsNothing);
    expect(find.text('${l10n.providerGuideReady} · MiniMax'), findsOneWidget);
    expect(h.continues, 0);
  });

  testWidgets('closing cloud setup applies nothing and switching back keeps local', (tester) async {
    final h = _Harness();
    await _pumpGuide(tester, h);

    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('provider_guide_cloud_confirm')), findsOneWidget);
    // Dismiss the sheet with its own Cancel button without enabling anything.
    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud_cancel')));
    await _settleSheet(tester);
    expect(find.byKey(const ValueKey('provider_guide_cloud_confirm')), findsNothing);
    expect(h.enabledCloud, isEmpty);
    expect(h.enabledLocal, isEmpty);

    await tester.tap(find.byKey(const ValueKey('provider_guide_local')));
    await tester.pumpAndSettle();
    final l10n = _l10n(tester);
    expect(find.text('${l10n.providerGuideDownload} · ${providerDownloadSize(532517120)}'), findsOneWidget);
  });

  testWidgets('the guide exposes no raw local model ids and no unified-channel section', (tester) async {
    final h = _Harness();
    await _pumpGuide(tester, h);

    for (final id in kModels) {
      expect(find.text(id), findsNothing, reason: 'raw id $id must stay off the guide');
    }
    expect(find.textContaining('edge-llama'), findsNothing);
    expect(find.textContaining('cactus-'), findsNothing);
    expect(find.byKey(const ValueKey('provider_route_llm')), findsNothing);
  });

  testWidgets('320 pt and 200% text do not overflow the guide', (tester) async {
    final h = _Harness();
    await _pumpGuide(tester, h, size: const Size(320, 640), textScaler: const TextScaler.linear(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('320 pt and 200% text do not overflow the picker sheet', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: OmiButton(
              key: const ValueKey('open_picker'),
              label: 'Open',
              onPressed: () => showLocalLlmPicker(context, selectedId: kEdgeLight),
            ),
          ),
        ),
      ),
    ));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('open_picker')));
    await _settleSheet(tester);

    expect(find.byKey(const ValueKey('provider_llm_confirm')), findsOneWidget);
    expect(tester.takeException(), isNull);

    final toggle = find.byKey(const ValueKey('provider_llm_advanced'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pump();
    expect(find.byKey(const ValueKey('provider_llm_cactus')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await _closeSheet(tester);
    expect(find.byKey(const ValueKey('provider_llm_confirm')), findsNothing);
  });

  testWidgets('cloud setup at 320 pt and 200% text does not overflow', (tester) async {
    final h = _Harness();
    // Open the real sheet at the normal scale, then reflow it at 200%: the
    // picker row above is not reachable once its text doubles.
    await _pumpGuide(tester, h, size: const Size(320, 640), textScaler: null);
    final cloud = find.byKey(const ValueKey('provider_guide_cloud'));
    await tester.ensureVisible(cloud);
    await tester.pump();
    // The footer owns the lower part of a narrow screen; scroll the row clear.
    await tester.drag(find.byType(SingleChildScrollView).first, const Offset(0, -120));
    await tester.pump();
    await tester.tap(cloud);
    await _settleSheet(tester);
    await tester.tap(find.byKey(const ValueKey('provider_cards_continue')));
    await _settleSheet(tester);
    expect(find.byKey(const ValueKey('provider_guide_cloud_confirm')), findsOneWidget);

    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final confirm = find.byKey(const ValueKey('provider_guide_cloud_confirm'));
    await tester.ensureVisible(confirm);
    await tester.pump();
    expect(find.byKey(const ValueKey('provider_guide_cloud_key')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('provider_guide_cloud_cancel')));
    await _settleSheet(tester);
    expect(confirm, findsNothing);
  });

  testWidgets('RTL locale lays out right-to-left without overflow and targets are 44+ pt', (tester) async {
    final h = _Harness();
    await _pumpGuide(tester, h, size: const Size(360, 740), locale: const Locale('ar'));

    final guide = find.byKey(const ValueKey('provider_guide'));
    expect(tester.takeException(), isNull);
    expect(Directionality.of(tester.element(guide)), TextDirection.rtl);
    expect(tester.getSize(find.byKey(const ValueKey('provider_guide_local'))).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(find.byKey(const ValueKey('provider_guide_cloud'))).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(find.byKey(const ValueKey('provider_cards_continue'))).height, greaterThanOrEqualTo(44));
    expect(tester.getSize(find.byKey(const ValueKey('provider_cards_skip'))).height, greaterThanOrEqualTo(44));
  });
}
