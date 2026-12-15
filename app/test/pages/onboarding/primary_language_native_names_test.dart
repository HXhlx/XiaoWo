import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/onboarding/primary_language/primary_language_widget.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  Future<void> pumpSelector(WidgetTester tester, Map<String, String> languages) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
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
          body: LanguageSelectorWidget(
            availableLanguages: languages,
            selectedLanguage: 'zh',
            languageScrollController: ScrollController(),
            onLanguageSelected: (_, __) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('简体中文 is rendered as 简体中文, not as the English label', (tester) async {
    // The bundled list labels zh as "Chinese (Mandarin, Simplified)".
    await pumpSelector(tester, {
      'English': 'en',
      'Chinese (Mandarin, Simplified)': 'zh',
      'Japanese': 'ja',
    });

    expect(find.text('简体中文'), findsOneWidget);
    expect(find.text('Chinese (Mandarin, Simplified)'), findsNothing);
    expect(find.text('English'), findsOneWidget);
    expect(find.text('日本語'), findsOneWidget);
  });

  testWidgets('a served list with only the bare code still shows 简体中文', (tester) async {
    await pumpSelector(tester, {'zh': 'zh', 'en': 'en'});
    expect(find.text('简体中文'), findsOneWidget);
    expect(find.text('English'), findsOneWidget);
  });
}
