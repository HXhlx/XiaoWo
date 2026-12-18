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

  test('the local fork hides the empty What\'s New shell everywhere', () {
    expect(localForkHiddenDestinations, contains(SettingsDestination.whatsNew));
    expect(settingsDestinationHidden(SettingsDestination.whatsNew, localFork: true), isTrue);
    expect(settingsDestinationHidden(SettingsDestination.whatsNew, localFork: false), isFalse);
    // Settings search and openSettingsDestination both gate on this helper.
    expect(searchSettings(en, en.whatsNew, scope, localFork: true), isEmpty);
    expect(
      searchSettings(en, en.whatsNew, scope, localFork: false).map((e) => e.destination),
      contains(SettingsDestination.whatsNew),
    );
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

  test('local fork hides creator payouts and developer integration search rows', () {
    expect(settingsDestinationHidden(SettingsDestination.creatorPayouts, localFork: true), isTrue);
    expect(settingsDestinationHidden(SettingsDestination.creatorPayouts, localFork: false), isFalse);
    expect(searchSettings(en, en.creatorPayouts, scope, localFork: true), isEmpty);
    expect(
      searchSettings(en, en.creatorPayouts, scope, localFork: false).map((e) => e.destination),
      contains(SettingsDestination.creatorPayouts),
    );
    for (final key in [en.developerApi, en.mcp]) {
      final integrationRows = <String>[
        'developer_api_keys_section.dart',
        'developer_mcp_section.dart',
      ];
      expect(
        searchSettings(en, key, scope, localFork: true).where(
          (e) => integrationRows.any(e.rowFile.endsWith),
        ),
        isEmpty,
        reason: '$key must not be searchable in the local fork',
      );
      expect(
        searchSettings(en, key, scope, localFork: false).where(
          (e) => integrationRows.any(e.rowFile.endsWith),
        ),
        isNotEmpty,
        reason: '$key must stay searchable upstream',
      );
    }
  });

  test('local fork skips billing and integration startup loads', () {
    expect(loadsPaidStartupSurfaces(localFork: true), isFalse);
    expect(loadsPaidStartupSurfaces(localFork: false), isTrue);
  });

  test('local fork hides Developer Settings and its search rows for ordinary readers', () {
    expect(showsDeveloperSettings(localFork: true, debugBuild: false, devModeEnabled: false), isFalse);
    expect(settingsDestinationHidden(SettingsDestination.developer, localFork: true), isTrue);

    for (final query in [
      en.developerSettings,
      en.debugLogs,
      en.webhooks,
      en.conversationEvents,
      en.realTimeTranscript,
      en.audioBytes,
      en.daySummary,
      en.transcriptionDiagnostics,
    ]) {
      expect(
        searchSettings(en, query, scope, localFork: true).where(
          (e) => e.destination == SettingsDestination.developer,
        ),
        isEmpty,
        reason: '$query must not be searchable in the local fork',
      );
    }

    // Provider cards are a core local-fork surface and stay searchable.
    expect(
      searchSettings(en, en.providerCards, scope, localFork: true).map((e) => e.destination),
      contains(SettingsDestination.providerCards),
    );
  });

  test('debug builds and an already-enabled dev switch keep Developer Settings reachable', () {
    expect(showsDeveloperSettings(localFork: true, debugBuild: true, devModeEnabled: false), isTrue);
    expect(showsDeveloperSettings(localFork: true, debugBuild: false, devModeEnabled: true), isTrue);
    expect(settingsDestinationHidden(SettingsDestination.developer, localFork: true, debugBuild: true), isFalse);
    expect(settingsDestinationHidden(SettingsDestination.developer, localFork: true, devModeEnabled: true), isFalse);
    expect(
      searchSettings(en, en.developerSettings, scope, localFork: true, debugBuild: true).map((e) => e.destination),
      contains(SettingsDestination.developer),
    );
    expect(
      searchSettings(en, en.debugLogs, scope, localFork: true, devModeEnabled: true).map((e) => e.destination),
      contains(SettingsDestination.developer),
    );
  });

  test('upstream keeps Developer Settings and its search rows', () {
    expect(showsDeveloperSettings(localFork: false, debugBuild: false, devModeEnabled: false), isTrue);
    expect(settingsDestinationHidden(SettingsDestination.developer, localFork: false), isFalse);
    expect(
      searchSettings(en, en.developerSettings, scope, localFork: false).map((e) => e.destination),
      contains(SettingsDestination.developer),
    );
    expect(
      searchSettings(en, en.debugLogs, scope, localFork: false).map((e) => e.destination),
      contains(SettingsDestination.developer),
    );
  });
}
