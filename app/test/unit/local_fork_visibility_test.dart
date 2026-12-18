import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/env/local_fork.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/settings/settings_search_index.dart';

void main() {
  final en = lookupAppLocalizations(const Locale('en'));
  const scope = SettingsSearchScope(deviceConnected: true, supportLinks: true, android: true);

  test('the local build shows the phone mic and headset mic rows on Android', () {
    // The account-free build has both rows; a build that lost the define
    // silently hid them, which is how the missing define was spotted.
    expect(showsLocalRecordingToggles(localFork: true, isAndroid: true), isTrue);
    expect(showsLocalRecordingToggles(localFork: true, isAndroid: false), isFalse);
    expect(showsLocalRecordingToggles(localFork: false, isAndroid: true), isFalse);
    expect(showsLocalRecordingToggles(localFork: false, isAndroid: false), isFalse);
  });

  test('offline chat is allowed only for the local fork with a ready model', () {
    expect(allowsOfflineChat(localFork: true, localModelReady: true), isTrue);
    // A cloud route keeps the connectivity gate even with a model on disk.
    expect(allowsOfflineChat(localFork: false, localModelReady: true), isFalse);
    // A local fork without a downloaded model keeps the gate too.
    expect(allowsOfflineChat(localFork: true, localModelReady: false), isFalse);
  });

  test('the local fork hides the empty What\'s New shell', () {
    expect(showsWhatsNew(localFork: true), isFalse);
    expect(showsWhatsNew(localFork: false), isTrue);
  });

  test('local fork hides every account and cloud destination', () {
    for (final destination in localForkHiddenDestinations) {
      expect(settingsDestinationHidden(destination, localFork: true), isTrue);
    }
  });

  test('upstream build hides nothing', () {
    for (final destination in SettingsDestination.values) {
      expect(settingsDestinationHidden(destination, localFork: false), isFalse);
    }
  });

  test('local fork search skips hidden destinations', () {
    expect(searchSettings(en, en.account, scope, localFork: true), isEmpty);
    expect(searchSettings(en, en.planAndUsage, scope, localFork: true), isEmpty);
    expect(searchSettings(en, en.integrations, scope, localFork: true), isEmpty);
    expect(searchSettings(en, en.connectAnAgent, scope, localFork: true), isEmpty);
    expect(
      searchSettings(en, en.memories, scope, localFork: true).map((e) => e.destination),
      contains(SettingsDestination.memories),
    );
  });

  test('upstream search still finds account rows', () {
    expect(
      searchSettings(en, en.account, scope, localFork: false).map((e) => e.destination),
      contains(SettingsDestination.profile),
    );
    expect(
      searchSettings(en, en.deleteAccountTitle, scope, localFork: false).map((e) => e.destination),
      contains(SettingsDestination.deleteAccount),
    );
  });
}
