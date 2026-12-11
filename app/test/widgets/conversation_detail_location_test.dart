import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/backend/schema/geolocation.dart';
import 'package:omi/backend/schema/structured.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/conversation_detail/conversation_detail_provider.dart';
import 'package:omi/pages/conversation_detail/widgets.dart';
import 'package:omi/providers/conversation_provider.dart';

final _start = DateTime.utc(2026, 12, 11, 10);

ServerConversation _conversation({Geolocation? geolocation}) => ServerConversation(
      id: 'conv-loc',
      createdAt: _start,
      startedAt: _start,
      finishedAt: _start.add(const Duration(minutes: 1)),
      structured: Structured('Lunch', ''),
      geolocation: geolocation,
    );

Future<void> _pump(WidgetTester tester, ServerConversation conversation) async {
  final provider = ConversationDetailProvider()
    ..selectedDate = conversationLocalDayKey(conversation.createdAt)
    ..setCachedConversation(conversation);
  addTearDown(provider.dispose);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: ChangeNotifierProvider<ConversationDetailProvider>.value(
        value: provider,
        child: const Scaffold(body: GetGeolocationWidgets()),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('a conversation with a place shows one location line', (tester) async {
    await _pump(
      tester,
      _conversation(
        geolocation: Geolocation(
          latitude: 30.5728,
          longitude: 104.0668,
          accuracy: 10,
          time: _start,
          captureSource: 'current_position',
        ),
      ),
    );
    expect(find.byKey(const ValueKey('conversation-location-coordinates')), findsOneWidget);
    expect(find.text('30.5728, 104.0668'), findsOneWidget);
  });

  testWidgets('a conversation without a place shows nothing', (tester) async {
    await _pump(tester, _conversation());
    expect(find.byKey(const ValueKey('conversation-location-coordinates')), findsNothing);
    expect(find.byKey(const ValueKey('conversation_location_map')), findsNothing);
  });
}
