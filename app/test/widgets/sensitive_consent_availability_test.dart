import 'dart:convert';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/env/local_fork.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/settings/sensitive_consent_page.dart';
import 'package:omi/services/compliance/sensitive_consent_service.dart';

final _en = lookupAppLocalizations(const Locale('en'));

Widget _page() => const MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: [Locale('en')],
      home: SensitiveConsentPage(),
    );

Finder _row(SensitiveInfoType type) => find.byKey(ValueKey('sensitive_consent_${type.storageKey}'));

String _buildLabel() => localFork ? 'local fork' : 'default';

Future<void> _prepare(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  await SharedPreferencesUtil.init();
  await tester.binding.setSurfaceSize(const Size(800, 1400));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

Future<void> _withPlatform(TargetPlatform platform, Future<void> Function() body) async {
  debugDefaultTargetPlatformOverride = platform;
  try {
    await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

Future<void> _grantFromRow(WidgetTester tester, SensitiveInfoType type) async {
  await tester.tap(_row(type));
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('sensitive_consent_checkbox')), findsOneWidget);
  await tester.tap(find.byKey(const Key('sensitive_consent_checkbox')));
  await tester.pump();
  await tester.tap(find.byKey(const Key('sensitive_consent_agree')));
  await tester.pumpAndSettle();
}

Future<void> _withdrawFromRow(WidgetTester tester, SensitiveInfoType type) async {
  await tester.tap(find.descendant(of: _row(type), matching: find.text(_en.sensitiveConsentWithdraw)));
  await tester.pumpAndSettle();
  expect(find.text(_en.sensitiveConsentWithdrawTitle), findsOneWidget);
  final confirm = find.descendant(
    of: find.byWidgetPredicate((widget) => widget is AlertDialog || widget is CupertinoAlertDialog),
    matching: find.text(_en.sensitiveConsentWithdraw),
  );
  expect(confirm, findsOneWidget);
  await tester.tap(confirm);
  await tester.pump();
  await tester.pump(const Duration(seconds: 2));
  await tester.pumpAndSettle();
}

Future<void> _checkRowsAndGrants(WidgetTester tester, TargetPlatform platform) async {
  const appleOnly = {SensitiveInfoType.health, SensitiveInfoType.reminders};
  final hidesAppleOnly = localFork && platform == TargetPlatform.android;

  await tester.pumpWidget(_page());
  await tester.pumpAndSettle();

  for (final type in SensitiveInfoType.values) {
    final hidden = hidesAppleOnly && appleOnly.contains(type);
    expect(_row(type), hidden ? findsNothing : findsOneWidget, reason: '${type.storageKey} row');
    expect(find.text(sensitiveConsentItemName(_en, type)), hidden ? findsNothing : findsOneWidget,
        reason: '${type.storageKey} title');
  }

  await _grantFromRow(tester, SensitiveInfoType.location);
  expect(SensitiveConsentService.instance.hasConsent(SensitiveInfoType.location), isTrue);
  expect(
    find.descendant(of: _row(SensitiveInfoType.location), matching: find.text(_en.sensitiveConsentWithdraw)),
    findsOneWidget,
  );

  if (hidesAppleOnly) {
    final context = tester.element(find.byType(SensitiveConsentPage));
    final prefs = await SharedPreferences.getInstance();
    for (final type in appleOnly) {
      expect(await SensitiveConsentService.instance.ensureConsent(context, type), isFalse);
      expect(find.byKey(const Key('sensitive_consent_checkbox')), findsNothing);
      expect(SensitiveConsentService.instance.hasConsent(type), isFalse);
      expect(prefs.getString('sensitiveConsent.${type.storageKey}'), isNull);
    }
  } else {
    for (final type in appleOnly) {
      await _grantFromRow(tester, type);
      expect(SensitiveConsentService.instance.hasConsent(type), isTrue);
      expect(
        find.descendant(of: _row(type), matching: find.text(_en.sensitiveConsentWithdraw)),
        findsOneWidget,
      );
    }
  }
}

Future<Map<SensitiveInfoType, String>> _presetHistoricalRecords(List<SensitiveInfoType> types) async {
  final rawByType = <SensitiveInfoType, String>{};
  for (final type in types) {
    final record = SensitiveConsentRecord(
      version: SensitiveConsentService.currentVersion,
      grantedAt: DateTime.utc(2026, 12, 18, 9, 30),
      scope: 'sensitive_personal_information_processing',
    );
    final raw = jsonEncode(record.toJson());
    await SharedPreferencesUtil().saveString('sensitiveConsent.${type.storageKey}', raw);
    rawByType[type] = raw;
  }
  return rawByType;
}

Future<void> _checkExistingRecords(WidgetTester tester, TargetPlatform platform) async {
  final hidesAppleOnly = localFork && platform == TargetPlatform.android;
  final service = SensitiveConsentService.instance;
  const appleOnly = [SensitiveInfoType.health, SensitiveInfoType.reminders];
  final rawBefore = await _presetHistoricalRecords(appleOnly);
  final prefs = await SharedPreferences.getInstance();
  final grantedAtBefore = {
    for (final type in appleOnly) type: service.recordFor(type)?.grantedAt,
  };
  for (final type in appleOnly) {
    expect(rawBefore[type], isNotNull);
    expect(grantedAtBefore[type], isNotNull);
  }

  await tester.pumpWidget(_page());
  await tester.pumpAndSettle();

  for (final type in appleOnly) {
    expect(_row(type), findsOneWidget);
    expect(find.descendant(of: _row(type), matching: find.text(_en.sensitiveConsentWithdraw)), findsOneWidget);
    expect(service.recordFor(type)?.grantedAt, grantedAtBefore[type]);
    expect(service.hasConsent(type), hidesAppleOnly ? isFalse : isTrue);
    expect(prefs.getString('sensitiveConsent.${type.storageKey}'), rawBefore[type]);
  }

  final context = tester.element(find.byType(SensitiveConsentPage));
  for (final type in appleOnly) {
    expect(await service.ensureConsent(context, type), hidesAppleOnly ? isFalse : isTrue);
    expect(find.byKey(const Key('sensitive_consent_checkbox')), findsNothing);
    expect(service.recordFor(type)?.grantedAt, grantedAtBefore[type]);
    expect(service.hasConsent(type), hidesAppleOnly ? isFalse : isTrue);
    expect(prefs.getString('sensitiveConsent.${type.storageKey}'), rawBefore[type]);
  }

  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
  await tester.pumpWidget(_page());
  await tester.pumpAndSettle();
  for (final type in appleOnly) {
    expect(service.recordFor(type)?.grantedAt, grantedAtBefore[type]);
    expect(prefs.getString('sensitiveConsent.${type.storageKey}'), rawBefore[type]);
  }

  for (final type in appleOnly) {
    await _withdrawFromRow(tester, type);
    expect(service.recordFor(type), isNull);
    expect(service.hasConsent(type), isFalse);
    expect(prefs.getString('sensitiveConsent.${type.storageKey}'), isNull);
    if (hidesAppleOnly) {
      expect(_row(type), findsNothing);
      expect(find.text(sensitiveConsentItemName(_en, type)), findsNothing);
      final context = tester.element(find.byType(SensitiveConsentPage));
      expect(await service.ensureConsent(context, type), isFalse);
      expect(find.byKey(const Key('sensitive_consent_checkbox')), findsNothing);
      expect(service.hasConsent(type), isFalse);
      expect(prefs.getString('sensitiveConsent.${type.storageKey}'), isNull);
    } else {
      expect(_row(type), findsOneWidget);
      expect(find.descendant(of: _row(type), matching: find.text(_en.sensitiveConsentGrant)), findsOneWidget);
      await tester.tap(_row(type));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sensitive_consent_checkbox')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sensitive_consent_decline')));
      await tester.pumpAndSettle();
      expect(service.hasConsent(type), isFalse);
      await _grantFromRow(tester, type);
      expect(service.hasConsent(type), isTrue);
      expect(prefs.getString('sensitiveConsent.${type.storageKey}'), isNotNull);
      expect(find.descendant(of: _row(type), matching: find.text(_en.sensitiveConsentWithdraw)), findsOneWidget);
    }
  }
}

void main() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('${_buildLabel()} ${platform.name} lists only available sensitive consent rows and grants them',
        (tester) async {
      await _prepare(tester);
      await _withPlatform(platform, () => _checkRowsAndGrants(tester, platform));
    });

    testWidgets('${_buildLabel()} ${platform.name} keeps existing health and reminders consents withdrawable',
        (tester) async {
      await _prepare(tester);
      await _withPlatform(platform, () => _checkExistingRecords(tester, platform));
    });
  }
}
