import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/onboarding/found_omi/found_omi_widget.dart';
import 'package:omi/pages/onboarding/name/name_widget.dart';
import 'package:omi/pages/onboarding/primary_language/primary_language_widget.dart';
import 'package:omi/pages/onboarding/variants/pocket/pocket_onboarding_flow.dart';
import 'package:omi/pages/settings/provider_cards_page.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:omi/providers/home_provider.dart';
import 'package:omi/providers/onboarding_provider.dart';
import 'package:omi/providers/user_provider.dart';
import '../../../integration_test/visual_audit/fakes.dart' show AuditDeviceProvider;
import '../../support/onboarding_provider_stub.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      // Resume at the language page, right before the providers page.
      'onboarding/pocket/v5/resumeStep/': 3,
    });
    await SharedPreferencesUtil.init();
  });

  testWidgets('the providers page follows the language page', (tester) async {
    await tester.pumpWidget(
      ChangeNotifierProvider<DeviceProvider>(
        create: (_) => AuditDeviceProvider(),
        child: _app(
          PocketOnboardingFlow(onComplete: ({required bool paywallShown}) async => true),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(ProviderCardsView), findsNothing);
    final language = tester.widget<PrimaryLanguageWidget>(find.byType(PrimaryLanguageWidget));
    language.goNext();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(ProviderCardsView), findsOneWidget);

    // The catalog cannot load in tests: the page must still be skippable to the pairing step.
    final skip = find.byKey(const ValueKey('provider_cards_skip'));
    expect(skip, findsOneWidget);
    await tester.tap(skip);
    await tester.pump();
    expect(find.byType(ProviderCardsView), findsNothing);
  });

  testWidgets('resuming at a v5 providers index renders the providers page', (tester) async {
    SharedPreferences.setMockInitialValues({'onboarding/pocket/v5/resumeStep/': 4});
    await SharedPreferencesUtil.init();

    await tester.pumpWidget(
      ChangeNotifierProvider<DeviceProvider>(
        create: (_) => AuditDeviceProvider(),
        child: _app(
          PocketOnboardingFlow(onComplete: ({required bool paywallShown}) async => true),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byType(ProviderCardsView), findsOneWidget);
  });

  testWidgets('a v4 resume index is not read', (tester) async {
    SharedPreferences.setMockInitialValues({
      'onboarding/pocket/v4/resumeStep/': 3,
      // Sign-in gave a name, so the fresh run starts at the first permission.
      'givenName': 'Reader',
    });
    await SharedPreferencesUtil.init();

    await tester.pumpWidget(
      ChangeNotifierProvider<DeviceProvider>(
        create: (_) => AuditDeviceProvider(),
        child: _app(
          PocketOnboardingFlow(onComplete: ({required bool paywallShown}) async => true),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(PrimaryLanguageWidget), findsNothing);
    expect(find.byType(ProviderCardsView), findsNothing);
  });

  testWidgets('the survey page is not part of the flow any more', (tester) async {
    // The last step of the flow is the name step; the "how did you find us"
    // survey that used to follow the first memory is gone.
    SharedPreferences.setMockInitialValues({'onboarding/pocket/v5/resumeStep/': 7});
    await SharedPreferencesUtil.init();

    await tester.pumpWidget(
      ChangeNotifierProvider<DeviceProvider>(
        create: (_) => AuditDeviceProvider(),
        child: _app(
          PocketOnboardingFlow(onComplete: ({required bool paywallShown}) async => true),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(NameWidget), findsOneWidget);
    expect(find.byType(FoundOmiWidget), findsNothing);
  });
}

Widget _app(Widget child) => MaterialApp(
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: MultiProvider(
        providers: [
          // The pairing step after a skip reads it; this test only needs the page swap.
          ChangeNotifierProvider<OnboardingProvider>(create: (_) => StubOnboardingProvider()),
          ChangeNotifierProvider<HomeProvider>(create: (_) => _StubHomeProvider()),
          ChangeNotifierProvider<UserProvider>(create: (_) => UserProvider()),
        ],
        child: child,
      ),
    );

/// The pairing page asks the home provider to look up the speaker profile; the
/// stub keeps that off the network.
class _StubHomeProvider extends HomeProvider {
  @override
  Future<void> setupHasSpeakerProfile() async {}
}
