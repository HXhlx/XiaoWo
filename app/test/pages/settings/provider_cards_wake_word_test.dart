import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/settings/wake_word_editor.dart';

Widget _host(Widget child) => MaterialApp(
      locale: const Locale('zh'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: child),
    );

void main() {
  testWidgets('preset fills display and tokens, save writes both', (tester) async {
    String? savedDisplay;
    String? savedTokens;
    const modelTokens = {'x', 'iǎo', 'w', 'ō', 'zh', 'ù', 'sh', 'ǒu'};
    await tester.pumpWidget(_host(
      WakeWordEditor(
        display: '小蜗',
        tokens: 'x iǎo w ō',
        modelTokens: modelTokens,
        onSave: (d, t) async {
          savedDisplay = d;
          savedTokens = t;
        },
        onError: (m) => fail(m),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('wake_word_preset_小蜗助手')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('wake_word_save')));
    await tester.pumpAndSettle();
    expect(savedDisplay, '小蜗助手');
    expect(savedTokens, 'x iǎo w ō zh ù sh ǒu');
  });

  testWidgets('unknown tokens are rejected', (tester) async {
    String? error;
    await tester.pumpWidget(_host(
      WakeWordEditor(
        display: '小蜗',
        tokens: 'x iǎo w ō',
        modelTokens: const {'x', 'iǎo'},
        onSave: (_, __) async => fail('must not save'),
        onError: (m) => error = m,
      ),
    ));
    await tester.enterText(find.byKey(const ValueKey('wake_word_tokens')), 'x iǎo q');
    await tester.tap(find.byKey(const ValueKey('wake_word_save')));
    await tester.pump();
    expect(error, isNotNull);
  });
}