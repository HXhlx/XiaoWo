import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/env/local_fork.dart' as env;
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/pages/onboarding/first_memory/first_memory_step.dart';
import 'package:omi/pages/onboarding/local/owner_voiceprint_step.dart';
import 'package:omi/pages/onboarding/variants/pocket/pocket_onboarding_flow.dart';
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/providers/conversation_provider.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:omi/providers/home_provider.dart';
import 'package:omi/providers/onboarding_provider.dart';
import 'package:omi/providers/user_provider.dart';

import '../../../integration_test/visual_audit/fakes.dart' show AuditDeviceProvider;
import '../../support/onboarding_provider_stub.dart';

/// The real pairing route into the next onboarding step on a narrow Chinese
/// screen. The step's own widget test hosts it in a Scaffold, so only this
/// route test sees the pushed page's surface.
void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      // Resume on the pairing step, as a first run after sign-in does.
      'onboarding/pocket/v5/resumeStep/': 5,
    });
    await SharedPreferencesUtil.init();
  });

  testWidgets('pairing skip reaches the next step on a readable surface', (tester) async {
    if (env.localFork) _writeReadyModels();

    await _openFromPairing(tester);

    // A build without the local-fork define keeps the upstream page.
    if (!env.localFork) {
      expect(tester.takeException(), isNull);
      expect(find.byType(OwnerVoiceprintStep), findsNothing);
      expect(find.byType(FirstMemoryStep), findsOneWidget);
      return;
    }

    // Scale only the voiceprint step: the pairing page has its own layout.
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pump();

    final owner = find.byType(OwnerVoiceprintStep);
    final record = find.byKey(const ValueKey('voiceprint_record'));
    final wake = find.byKey(const ValueKey('voiceprint_enable_wake'));
    for (var attempt = 0; attempt < 100 && !(record.evaluate().isNotEmpty && wake.evaluate().isNotEmpty); attempt++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(tester.takeException(), isNull);
    expect(owner, findsOneWidget);
    expect(record, findsOneWidget);
    expect(wake, findsOneWidget);
    expect(find.byKey(const ValueKey('voiceprint_download_model')), findsNothing);
    expect(find.byKey(const ValueKey('voiceprint_download_wake')), findsNothing);

    // The pushed page has Material's normal text, not WidgetsApp's error
    // fallback (48pt, double underline).
    expect(find.ancestor(of: owner, matching: find.byType(Material)), findsWidgets);
    final style = DefaultTextStyle.of(tester.element(owner)).style;
    expect(style.decoration, isNot(TextDecoration.underline));
    expect(style.fontSize, isNotNull);
    expect(style.fontSize!, lessThan(48));
    expect(MediaQuery.textScalerOf(tester.element(owner)).scale(10), closeTo(20, 0.01));

    // At this size the content scrolls; both controls must still be laid out
    // and reachable, with no overflow swallowed by the scroll view.
    final scrollable = find.descendant(of: owner, matching: find.byType(Scrollable)).first;
    await tester.scrollUntilVisible(record, 200, scrollable: scrollable);
    await tester.scrollUntilVisible(wake, 200, scrollable: scrollable);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getRect(record).bottom, lessThanOrEqualTo(tester.getRect(wake).top + 0.01));

    // The fixed footer stays on screen and its skip leaves the route.
    final screen = Offset.zero & (tester.view.physicalSize / tester.view.devicePixelRatio);
    for (final key in ['voiceprint_finish', 'voiceprint_skip']) {
      final rect = tester.getRect(find.byKey(ValueKey(key)));
      expect(screen.contains(rect.topLeft), isTrue);
      expect(screen.contains(rect.bottomRight - const Offset(0.01, 0.01)), isTrue);
    }
    await tester.tap(find.byKey(const ValueKey('voiceprint_skip')));
    await tester.pumpAndSettle();
    expect(find.byType(OwnerVoiceprintStep), findsNothing);
    expect(find.byType(FirstMemoryStep), findsOneWidget);
  });
}

Future<void> _openFromPairing(WidgetTester tester) async {
  tester.view.physicalSize = const Size(900, 2000);
  tester.view.devicePixelRatio = 2.34375;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(_app(PocketOnboardingFlow(onComplete: ({required bool paywallShown}) async => true)));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.tap(find.byKey(const Key('find_devices_not_now')));
  await tester.pumpAndSettle();
}

/// Readiness only checks that every model file exists and is non-empty.
void _writeReadyModels() {
  final dir = Directory.systemTemp.createTempSync('owner_voiceprint_route_');
  modelsRootOverrideForTesting = dir.path;
  addTearDown(() {
    modelsRootOverrideForTesting = null;
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  for (final relative in const [
    'diar/embedding.onnx',
    'diar/segmentation.onnx',
    'kws/encoder.int8.onnx',
    'kws/decoder.int8.onnx',
    'kws/joiner.int8.onnx',
    'kws/tokens.txt',
  ]) {
    final file = File('${dir.path}/$relative');
    file.parent.createSync(recursive: true);
    file.writeAsBytesSync(const [1, 2, 3]);
  }
}

Widget _app(Widget child) => MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, route) => MediaQuery(
        data: MediaQuery.of(context).copyWith(padding: const EdgeInsets.only(top: 24, bottom: 16)),
        child: route!,
      ),
      home: MultiProvider(
        providers: [
          ChangeNotifierProvider<DeviceProvider>(create: (_) => AuditDeviceProvider()),
          ChangeNotifierProvider<OnboardingProvider>(create: (_) => StubOnboardingProvider()),
          ChangeNotifierProvider<HomeProvider>(create: (_) => _StubHomeProvider()),
          ChangeNotifierProvider<UserProvider>(create: (_) => UserProvider()),
          // FirstMemoryStep's real capture path reads these after the skip;
          // the device-less first run never starts it.
          ChangeNotifierProvider<CaptureProvider>(create: (_) => CaptureProvider()),
          ChangeNotifierProvider<ConversationProvider>(create: (_) => ConversationProvider()),
        ],
        child: child,
      ),
    );

class _StubHomeProvider extends HomeProvider {
  @override
  Future<void> setupHasSpeakerProfile() async {}
}
