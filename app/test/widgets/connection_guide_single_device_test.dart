import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/widgets/connection_guide_sheet.dart';

/// 小蜗 is the only supported device; the guide must not offer third-party hardware.
void main() {
  testWidgets('the connection guide offers 小蜗 only', (tester) async {
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: const [Locale('en')],
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => ConnectionGuideSheet.show(context),
            child: const Text('guide'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('guide'));
    await tester.pumpAndSettle();

    expect(find.text('小蜗'), findsOneWidget);
    for (final other in [
      '小蜗 DevKit',
      'Omi Glass',
      'Plaud Note',
      'Bee',
      'Limitless',
      'Friend Pendant',
      'Fieldy',
      'Neo One',
      'Ray-Ban Meta',
      'Apple Watch',
    ]) {
      expect(find.text(other), findsNothing, reason: '$other is not a supported device');
    }
  });
}
