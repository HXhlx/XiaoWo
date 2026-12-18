/// The About page of the local fork: the version, the "check for updates" row and what the
/// check says when it is done.
///
/// The check and the browser are seams, so the test runs the whole page without a network.
library;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/env/legal_links.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/settings/settings_groups.dart';
import 'package:omi/services/update/update_check_result.dart';
import 'package:omi/services/update/update_manifest.dart';
import 'package:omi/services/update/update_service.dart';

import '../support/test_browser.dart';

const UpdateManifest _manifest = UpdateManifest(
  version: '0.2.0',
  versionCode: 994,
  apkUrl: 'https://github.com/HXhlx/XiaoWo/releases/download/v0.2.0/xiaowo-0.2.0.apk',
);

Widget _harness({
  required Future<UpdateCheckResult> Function() check,
  required Future<bool> Function(Uri uri) openUrl,
  bool hasUpdateChannel = true,
  bool? localForkOverride,
  LegalDocumentUrls? legalUrls,
}) {
  return MaterialApp(
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: const [Locale('en')],
    home: HelpAboutGroupPage(
      updateFlow: UpdateFlow(check: check, openUrl: openUrl),
      hasUpdateChannel: hasUpdateChannel,
      localForkOverride: localForkOverride,
      legalUrls: legalUrls,
    ),
  );
}

void main() {
  final row = find.byKey(const ValueKey('settings_row_check_for_updates'));

  testWidgets('a build without an update channel has no check row', (tester) async {
    await tester.pumpWidget(_harness(
      check: () async => const UpdateUpToDate(_manifest),
      openUrl: (uri) async => true,
      hasUpdateChannel: false,
    ));

    expect(row, findsNothing);
    expect(find.text('Check for Updates'), findsNothing);
  });

  testWidgets('the local fork hides the empty What\'s New shell but keeps updates', (tester) async {
    await tester.pumpWidget(_harness(
      check: () async => const UpdateUpToDate(_manifest),
      openUrl: (uri) async => true,
      localForkOverride: true,
    ));

    expect(find.byKey(const ValueKey('settings_row_whatsNew')), findsNothing);
    expect(find.text("What's New"), findsNothing);
    expect(row, findsOneWidget, reason: 'the separate update row stays');
    expect(find.text('Check for Updates'), findsOneWidget);
  });

  testWidgets('an upstream build shows What\'s New and keeps the update check', (tester) async {
    await tester.pumpWidget(_harness(
      check: () async => const UpdateUpToDate(_manifest),
      openUrl: (uri) async => true,
      localForkOverride: false,
    ));

    expect(find.byKey(const ValueKey('settings_row_whatsNew')), findsOneWidget);
    expect(find.text("What's New"), findsOneWidget);
    expect(row, findsOneWidget);
    expect(find.text('Check for Updates'), findsOneWidget);
  });

  testWidgets('the help page opens this build\'s legal documents', (tester) async {
    final browser = TestBrowser()..install();
    addTearDown(browser.dispose);

    await tester.pumpWidget(_harness(
      check: () async => const UpdateUpToDate(_manifest),
      openUrl: (uri) async => true,
      legalUrls: localLegalDocumentUrls,
    ));

    await tester.tap(find.byKey(const ValueKey('settings_row_privacy_policy')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings_row_terms_of_service')));
    await tester.pumpAndSettle();

    expect(browser.launches.map((launch) => launch.$1), [
      'https://xiaowozhushou.icu/privacy/',
      'https://xiaowozhushou.icu/terms/',
    ]);
  });

  testWidgets('a legal document that cannot open gives localized feedback', (tester) async {
    final browser = TestBrowser()
      ..opened = false
      ..install();
    addTearDown(browser.dispose);

    await tester.pumpWidget(_harness(
      check: () async => const UpdateUpToDate(_manifest),
      openUrl: (uri) async => true,
      legalUrls: localLegalDocumentUrls,
    ));

    await tester.tap(find.byKey(const ValueKey('settings_row_privacy_policy')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(browser.launches.single.$1, 'https://xiaowozhushou.icu/privacy/');
    expect(find.text('Could not open URL. Please try again.'), findsOneWidget);
  });

  testWidgets('the compile-default build with an update channel offers the check', (tester) async {
    await tester.pumpWidget(_harness(
      check: () async => const UpdateUpToDate(_manifest),
      openUrl: (uri) async => true,
    ));

    expect(row, findsOneWidget);
    expect(find.text('Check for Updates'), findsOneWidget);
  });

  testWidgets('a newer build is announced and its link opens', (tester) async {
    final opened = <Uri>[];
    await tester.pumpWidget(_harness(
      check: () async => const UpdateAvailable(_manifest),
      openUrl: (uri) async {
        opened.add(uri);
        return true;
      },
    ));

    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(find.text('New version v0.2.0 is available'), findsOneWidget);
    expect(opened, isEmpty);

    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(opened, [Uri.parse(_manifest.apkUrl)]);

    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
  });

  testWidgets('the newest build says so', (tester) async {
    await tester.pumpWidget(_harness(
      check: () async => const UpdateUpToDate(_manifest),
      openUrl: (uri) async => true,
    ));

    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(find.text("You're on the latest version"), findsOneWidget);

    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
  });

  testWidgets('a check that fails says so and offers another try', (tester) async {
    await tester.pumpWidget(_harness(
      check: () async => const UpdateCheckFailed(),
      openUrl: (uri) async => true,
    ));

    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(find.text('Please check your internet connection and try again'), findsOneWidget);
    expect(find.text('Try Again'), findsOneWidget);
    expect(find.text('Check for Updates'), findsOneWidget, reason: 'the row is still there');

    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
  });
}
