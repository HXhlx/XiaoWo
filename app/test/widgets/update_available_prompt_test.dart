/// The toast that tells the user a new build is ready: it says which version, it does not take
/// the screen away, and its Download action opens the APK link in the browser.
///
/// The browser is a seam: the test records the link instead of opening it.
library;

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/services/update/update_manifest.dart';
import 'package:omi/services/update/update_prompt.dart';

const UpdateManifest _manifest = UpdateManifest(
  version: '0.2.0',
  versionCode: 994,
  apkUrl: 'https://github.com/HXhlx/XiaoWo/releases/download/v0.2.0/xiaowo-0.2.0.apk',
  changelogUrl: 'https://xiaowozhushou.icu/changelog/',
);

Widget _harness({
  required Future<bool> Function(Uri uri) openUrl,
  UpdateManifest manifest = _manifest,
}) {
  return MaterialApp(
    localizationsDelegates: const [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    supportedLocales: const [Locale('en')],
    home: Scaffold(
      body: Builder(
        builder: (context) => Center(
          child: ElevatedButton(
            onPressed: () => showUpdateAvailablePrompt(context, manifest, openUrl: openUrl),
            child: const Text('trigger'),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('the toast names the version and offers the download', (tester) async {
    final opened = <Uri>[];
    await tester.pumpWidget(_harness(openUrl: (uri) async {
      opened.add(uri);
      return true;
    }));

    await tester.tap(find.text('trigger'));
    await tester.pumpAndSettle();

    expect(find.text('New version v0.2.0 is available'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
    expect(opened, isEmpty, reason: 'nothing is opened before the reader asks for it');

    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(opened, [Uri.parse(_manifest.apkUrl)]);

    // Let the toast time out so no timer is left behind.
    await tester.pump(const Duration(seconds: 11));
    await tester.pumpAndSettle();
  });

  testWidgets('a manifest without a download link shows nothing', (tester) async {
    await tester.pumpWidget(_harness(
      openUrl: (uri) async => true,
      manifest: const UpdateManifest(version: '0.2.0', versionCode: 994, apkUrl: ''),
    ));

    await tester.tap(find.text('trigger'));
    await tester.pumpAndSettle();

    expect(find.text('New version v0.2.0 is available'), findsNothing);
    expect(find.text('Download'), findsNothing);
  });
}
