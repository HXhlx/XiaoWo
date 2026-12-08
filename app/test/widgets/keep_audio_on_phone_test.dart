import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/conversations/local_storage_page.dart';
import 'package:omi/providers/sync_provider.dart';
import 'package:omi/services/wals/wal.dart';
import 'package:omi/services/wals/wal_derived_sync_views.dart';

class _Sync extends ChangeNotifier with WalDerivedSyncViews implements SyncProvider {
  int retentionPasses = 0;
  @override
  List<Wal> get allWals => const [];
  @override
  Future<void> refreshWals() async {}
  @override
  Future<void> applySyncedCopyRetention() async => retentionPasses++;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  Future<_Sync> pump(WidgetTester tester, Map<String, Object> prefs) async {
    SharedPreferences.setMockInitialValues(prefs);
    await SharedPreferencesUtil.init();
    final sync = _Sync();
    await tester.pumpWidget(ChangeNotifierProvider<SyncProvider>.value(
      value: sync,
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: LocalStoragePage(),
      ),
    ));
    await tester.pump();
    return sync;
  }

  Finder checkOn(String key) => find.descendant(of: find.byKey(Key(key)), matching: find.byIcon(Icons.check));

  testWidgets('a new install shows 7 days chosen among 1, 3, 7, 14 and 30', (tester) async {
    await pump(tester, {});
    expect(find.text('Keep audio on phone'), findsOneWidget);
    for (final days in LocalStoragePage.dayChoices) {
      expect(find.text('$days days'), findsOneWidget, reason: 'the $days-day row is shown');
      expect(find.byKey(Key('keep_audio_$days')), findsOneWidget);
    }
    expect(checkOn('keep_audio_7'), findsOneWidget);
    expect(checkOn('keep_audio_1'), findsNothing);
    expect(find.text('Always'), findsNothing, reason: '"Always" exceeds the 30-day ceiling and is gone');
  });

  testWidgets('a stored 14 days shows 14 chosen', (tester) async {
    await pump(tester, {'localAudioRetentionDays': 14});
    expect(checkOn('keep_audio_14'), findsOneWidget);
    expect(checkOn('keep_audio_7'), findsNothing);
  });

  testWidgets('a longer window applies at once, with no confirmation', (tester) async {
    final sync = await pump(tester, {'localAudioRetentionDays': 7});
    await tester.tap(find.byKey(const Key('keep_audio_14')));
    await tester.pumpAndSettle();
    expect(SharedPreferencesUtil().localAudioRetentionDays, 14);
    expect(sync.retentionPasses, 1, reason: 'the sweep runs with the new window');
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('a shorter window asks first: cancel keeps the window, confirm removes older audio', (tester) async {
    final sync = await pump(tester, {'localAudioRetentionDays': 14});
    await tester.tap(find.byKey(const Key('keep_audio_1')));
    await tester.pumpAndSettle();
    expect(find.text('Keep only the last 1 days?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(SharedPreferencesUtil().localAudioRetentionDays, 14);
    expect(sync.retentionPasses, 0);

    await tester.tap(find.byKey(const Key('keep_audio_1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove older audio'));
    await tester.pumpAndSettle();
    expect(SharedPreferencesUtil().localAudioRetentionDays, 1);
    expect(sync.retentionPasses, 1);
    expect(checkOn('keep_audio_1'), findsOneWidget);
  });

  test('the settings row value is the chosen day count', () async {
    for (final (prefs, value) in [
      (<String, Object>{}, '7 days'),
      (<String, Object>{'localAudioRetentionDays': 1}, '1 days'),
      (<String, Object>{'localAudioRetentionDays': 30}, '30 days'),
      // A legacy "Always" install's migration output reads as the ceiling.
      (<String, Object>{'localAudioRetentionDays': 30, 'unlimitedLocalStorageEnabled': true}, '30 days'),
    ]) {
      SharedPreferences.setMockInitialValues(prefs);
      await SharedPreferencesUtil.init();
      expect(keepAudioOnPhoneValue(lookupAppLocalizations(const Locale('en'))), value, reason: '$prefs');
    }
  });
}
