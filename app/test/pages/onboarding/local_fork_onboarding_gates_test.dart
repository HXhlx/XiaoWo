import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:omi/env/local_fork.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/onboarding/ai_consent_widget.dart';
import 'package:omi/providers/auth_provider.dart';

void main() {
  test('the account-free build never offers the account switch', () {
    expect(showsAccountSwitch(localFork: true), isFalse);
    expect(showsAccountSwitch(localFork: false), isTrue);
  });

  test('the account-free build opens the onboarding wrapper', () {
    expect(opensOnboardingWrapper(localFork: true), isTrue);
    expect(opensOnboardingWrapper(localFork: false), isFalse);
  });

  test('the canonical local-dev define set declares the account-free define', () {
    // The app reads this exact name and the build validator requires it, so a
    // build that drops it would ship the account surfaces again.
    final defines = File('scripts/local_dev_dart_defines.sh').readAsStringSync();
    expect(defines, contains('OMI_LOCAL_FORK=true'));
    final app = File('lib/env/local_fork.dart').readAsStringSync();
    expect(app, contains("bool.fromEnvironment('OMI_LOCAL_FORK')"));
  });

  testWidgets('the consent step of the account-free build has no account switch', (tester) async {
    final auth = AuthenticationProvider(initializeListeners: false);
    addTearDown(auth.dispose);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ChangeNotifierProvider<AuthenticationProvider>.value(
        value: auth,
        child: Scaffold(
          body: AiConsentWidget(
            showUseDifferentAccount: showsAccountSwitch(localFork: true),
            onAgree: () {},
            onUseDifferentAccount: () async {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('ai_consent_use_different_account')), findsNothing);
    expect(find.byKey(const Key('ai_consent_agree')), findsOneWidget);
  });

  testWidgets('the account switch is there for a build that has accounts', (tester) async {
    final auth = AuthenticationProvider(initializeListeners: false);
    addTearDown(auth.dispose);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ChangeNotifierProvider<AuthenticationProvider>.value(
        value: auth,
        child: Scaffold(
          body: AiConsentWidget(
            showUseDifferentAccount: showsAccountSwitch(localFork: false),
            onAgree: () {},
            onUseDifferentAccount: () async {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('ai_consent_use_different_account')), findsOneWidget);
  });
}
