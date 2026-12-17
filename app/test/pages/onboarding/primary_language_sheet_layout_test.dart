import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/onboarding/primary_language/primary_language_widget.dart';
import 'package:omi/ui/components/omi_sheet.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// The language picker must keep its last row above the sheet's bottom edge, not sliced by it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  Future<void> openSheet(WidgetTester tester, Size logicalSize, Map<String, String> languages) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = logicalSize;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showOmiSheet<void>(
                context: context,
                title: context.l10n.selectPrimaryLanguage,
                builder: (_) => LanguageSelectorWidget(
                  availableLanguages: languages,
                  selectedLanguage: 'zh',
                  languageScrollController: ScrollController(),
                  onLanguageSelected: (_, __) {},
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('tablet landscape: the last row ends above the sheet bottom edge', (tester) async {
    final languages = {for (var i = 0; i < 60; i++) 'Language $i': 'l$i'};
    await openSheet(tester, const Size(1280, 800), languages);

    final list = find.descendant(
      of: find.byType(LanguageSelectorWidget),
      matching: find.byType(ListView),
    );
    await tester.drag(list, const Offset(0, -5000));
    await tester.pumpAndSettle();

    final selectorBottom = tester.getBottomLeft(find.byType(LanguageSelectorWidget)).dy;
    final lastRow = find.ancestor(of: find.text('Language 59'), matching: find.byType(ListTile));
    expect(lastRow, findsOneWidget);
    expect(
      tester.getBottomLeft(lastRow).dy,
      lessThanOrEqualTo(selectorBottom - 8),
      reason: 'last row must sit fully inside the sheet, not flush against its bottom edge',
    );
  });

  testWidgets('a short sheet lays out without overflow', (tester) async {
    final languages = {for (var i = 0; i < 60; i++) 'Language $i': 'l$i'};
    await openSheet(tester, const Size(393, 420), languages);
    expect(tester.takeException(), isNull);
    expect(find.byType(LanguageSelectorWidget), findsOneWidget);
  });
}
