import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/backend/schema/structured.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/models/subscription.dart';
import 'package:omi/pages/conversations/home/home_locked_row.dart';
import 'package:omi/pages/conversations/home/home_model.dart';
import 'package:omi/ui/ui.dart';

/// The one Home row for everything over the plan's limit. This fork sells no plan, so the row is
/// informational: it counts the recordings and says they are kept. It carries no Unlock action and
/// does not open anything.
const _title = 'Planning the next team meeting';

void main() {
  HomeLockedRow lockedDay(int conversations, {int held = 0}) => HomeLockedRow(
        day: DateTime(2020, 1, 1),
        conversations: [
          for (var i = 0; i < conversations; i++)
            ServerConversation(
              id: 'locked-$i',
              createdAt: DateTime.utc(2020, 1, 1, 12 - i),
              structured: Structured('$_title $i', 'Overview', emoji: '📝'),
              isLocked: true,
            ),
        ],
        held: [
          for (var i = 0; i < held; i++) HeldAudioRecording(id: 'held-$i', startedAt: 1577872800 + i, seconds: 60)
        ],
      );

  Future<void> pump(WidgetTester tester, HomeLockedRow row) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    OmiColors.active = OmiPalette.light;
    await tester.pumpWidget(MaterialApp(
      theme: buildOmiTheme(brightness: Brightness.light),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: const [Locale('en')],
      home: Scaffold(body: ListView(children: [HomeLockedRowView(row: row)])),
    ));
  }

  tearDown(() => OmiColors.active = OmiPalette.light);

  testWidgets('a day over the plan is one count row that says the recordings are kept', (tester) async {
    await pump(tester, lockedDay(3, held: 2));
    expect(find.text('5 recordings waiting'), findsOneWidget);
    expect(find.text('Kept safe until your allowance resets'), findsOneWidget);
    // No titles leak from behind the lock, and there is no dead action to tap.
    expect(find.textContaining(_title), findsNothing);
    expect(find.text('Unlock'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a single recording uses the singular count', (tester) async {
    await pump(tester, lockedDay(1));
    expect(find.text('1 recording waiting'), findsOneWidget);
    expect(find.text('Kept safe until your allowance resets'), findsOneWidget);
  });
}
