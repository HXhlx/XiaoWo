import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Phase-one brand guard. Reads the frozen ARB files (never the generated
/// localizations) and the Android flavor block, and asserts:
///   * every user-visible "Omi" (word-boundary, case-sensitive) is either a
///     deliberate technical usage (whitelist, each with a reason) or a
///     registered pending rename (待改名登记);
///   * every registered pending rename still actually hits the current ARB,
///     so a key cannot be renamed in the file and left stale in the registry;
///   * the dev / prod Android `app_name` are the 小蜗 names.
/// The ARB copy is intentionally NOT rewritten here — the renames land in the
/// pending registry and the phase report, per the phase brief.
void main() {
  // flutter test runs from the package root (app/), same as test.sh.
  test('user-visible Omi stays within whitelist ∪ pending-rename registry', () {
    final hits = <String, Set<String>>{};
    for (final locale in const ['zh', 'en']) {
      final arb = jsonDecode(File('lib/l10n/app_$locale.arb').readAsStringSync()) as Map<String, dynamic>;
      final reg = RegExp(r'\bOmi\b');
      hits[locale] = {
        for (final e in arb.entries)
          if (!e.key.startsWith('@') && e.value is String && reg.hasMatch(e.value as String)) e.key,
      };
    }

    // Technical usages are deliberate, non-copy references to the Omi name
    // (for example a stable key or a brand token a product API accepts).
    // None of the current hits are technical: every one is user-facing Omi
    // Pro / Omi Cloud / Omi Glass copy. Kept as an explicit empty list so the
    // assertion form is stable when a technical hit later exists.
    const whitelist = <String, String>{
      // 'en:someKey': 'reason — emitted to a third party that still expects the Omi name',
    };

    // 待改名登记 — user-visible Omi Pro / Omi Cloud / Omi Glass copy the app
    // still ships. Registered here and listed in the phase report; the ARB is
    // not edited in this phase. Format: '<locale>:<key>' -> current value.
    const pending = <String, String>{
      'zh:playPurchasePending': '付款待处理。Google Play 确认后 Omi Pro 即会开始。',
      'en:unlimitedPlan': 'Omi Pro',
      'en:upgradeToUnlimited': 'Upgrade to Omi Pro',
      'en:upgradeToPro': 'Upgrade to Omi Pro',
      'en:getOmiUnlimitedFree': 'Get Omi Pro for free by contributing your data to train AI models.',
      'en:considerOmiCloud': 'Consider using Omi Cloud for better performance.',
      'en:pairingTitleOmiGlass': 'Turn on Omi Glass',
      'en:getFreeUnlimitedAccess': 'Get Omi Pro Free',
      'en:chatAppsPartOfPro': 'Chat apps are part of Omi Pro',
      'en:chatAppsLocked': 'Requires Omi Pro',
      'en:paywallTrialBrand': 'Omi Pro',
      'en:paywallTrialFreeDaysBody': '{days} days of Omi Pro, on us.',
      'en:paywallTrialCodeHint': 'Have an Omi Pro code? Add it on the next screen.',
      'en:paywallTrialStarted': 'Your {days}-day free trial of Omi Pro has started.',
      'en:chatAppsChannelPlanRequired': 'Available on Omi Pro',
      'en:onDeviceUpgradeBody': 'Upgrade to Omi Pro for speaker separation and higher accuracy',
      'en:onDeviceSummarizedByCloud': 'Summarized by Omi Cloud',
      'en:onDeviceWhyCloudTitle': 'Why Omi Cloud wrote this summary',
      'en:onDeviceRedoWithCloud': 'Redo with Omi Cloud',
      'en:onDeviceRedoHint': 'Upgrade to Omi Pro for speaker separation and higher accuracy',
      'en:onDeviceSummariesCloud': 'By Omi Cloud',
      'en:trialUpsellTitle': 'Try Omi Pro free for {days} days',
      'en:omiProPlanName': 'Omi Pro',
      'en:playPurchasePending': 'Your payment is pending. Omi Pro starts as soon as Google Play confirms it.',
    };

    final currentHits = {
      for (final e in hits.entries)
        for (final key in e.value) '${e.key}:$key',
    };

    final allowed = {...whitelist.keys, ...pending.keys};
    final outOfRegistry = currentHits.difference(allowed);
    expect(
      outOfRegistry,
      isEmpty,
      reason: 'user-visible "Omi" outside whitelist ∪ pending-rename: ${outOfRegistry.join(', ')}',
    );

    final stale = pending.keys.toSet().difference(currentHits);
    expect(
      stale,
      isEmpty,
      reason: 'registered pending renames no longer hit the ARB (drop from the registry): ${stale.join(', ')}',
    );
  });

  test('Android dev/prod app_name are the 小蜗 names', () {
    final gradle = File('android/app/build.gradle').readAsStringSync();
    expect(gradle, contains('resValue "string", "app_name", "小蜗助手"'));
    expect(gradle, contains('resValue "string", "app_name", "小蜗 Dev"'));
  });
}
