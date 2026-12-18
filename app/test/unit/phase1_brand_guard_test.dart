import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Phase-one brand guard. Reads the ARB files (never the generated
/// localizations) and the Android flavor block, and asserts:
///   * every user-visible "Omi" (word-boundary, case-sensitive) in English and
///     Chinese is either a deliberate technical usage (whitelist, each with a
///     reason) or a registered pending rename (待改名登记);
///   * every registered pending rename still actually hits the current ARB,
///     so a key cannot be renamed in the file and left stale in the registry;
///   * no locale ships user-visible Omi Pro / Omi Cloud copy or the dead
///     `/training` and `/wrapped` URLs (Omi Glass hardware copy stays);
///   * the three English Siri shortcut phrases are not translated in any
///     locale, and the Chinese Siri hints tell readers to use English;
///   * the dev / prod Android `app_name` are the 小蜗 names.
/// Later brand sweeps rewrote the ARBs, so the registry now pins only the
/// remaining hardware name instead of claiming every locale is untouched.
Map<String, Map<String, dynamic>> _loadArbs() {
  final arbs = <String, Map<String, dynamic>>{};
  for (final file in Directory('lib/l10n').listSync().whereType<File>()) {
    final match = RegExp(r'^app_([A-Za-z0-9_]+)\.arb$').firstMatch(file.uri.pathSegments.last);
    if (match == null) continue;
    arbs[match.group(1)!] = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  }
  return arbs;
}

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
    // Hardware Omi Glass copy remains pending; every Pro/Cloud hit is gone.
    const whitelist = <String, String>{
      // 'en:someKey': 'reason — emitted to a third party that still expects the Omi name',
    };

    // 待改名登记 — user-visible hardware Omi Glass copy the app still ships.
    // Kept explicit so the remaining hardware name stays visible in review.
    // Format: '<locale>:<key>' -> current value.
    const pending = <String, String>{
      'en:pairingTitleOmiGlass': 'Turn on Omi Glass',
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

  test('no locale ships Omi Pro/Cloud copy or dead training/wrapped URLs', () {
    final arbs = _loadArbs();
    expect(arbs, isNotEmpty);
    final banned = <String, RegExp>{
      'Omi Pro': RegExp(r'\bOmi\s+Pro\b', caseSensitive: false),
      'Omi Cloud': RegExp(r'\bOmi\s+Cloud\b', caseSensitive: false),
      '/training': RegExp(r'/training\b', caseSensitive: false),
      '/wrapped': RegExp(r'/wrapped\b', caseSensitive: false),
    };
    final hits = <String>[];
    for (final entry in arbs.entries) {
      final locale = entry.key;
      for (final message in entry.value.entries) {
        if (message.key.startsWith('@') || message.value is! String) continue;
        final value = message.value as String;
        for (final pattern in banned.entries) {
          if (pattern.value.hasMatch(value)) {
            hits.add('$locale:${message.key} (${pattern.key}): $value');
          }
        }
      }
    }
    expect(hits, isEmpty, reason: 'brand copy or dead links remain:\n${hits.join('\n')}');
  });

  test('Siri shortcut phrases stay native English and zh hints say English is required', () {
    final arbs = _loadArbs();
    const phrases = <String, String>{
      'siriShortcutsAskPhrase': 'Ask 小蜗',
      'siriShortcutsQuestionPhrase': 'Question for 小蜗',
      'siriShortcutsSearchPhrase': 'Search 小蜗',
    };
    for (final entry in arbs.entries) {
      for (final phrase in phrases.entries) {
        expect(
          entry.value[phrase.key],
          phrase.value,
          reason: '${entry.key}:${phrase.key} must keep its native Siri phrase',
        );
      }
    }
    final zh = arbs['zh'];
    expect(zh, isNotNull);
    for (final key in const [
      'siriShortcutsSetupHint',
      'siriShortcutsSearchHint',
      'firstCaptureSiriTip',
      'siriIndexSettingDescription',
    ]) {
      expect(zh![key], contains('英语'), reason: 'zh:$key must tell readers Siri commands use English');
    }
  });

  test('Android dev/prod app_name are the 小蜗 names', () {
    final gradle = File('android/app/build.gradle').readAsStringSync();
    expect(gradle, contains('resValue "string", "app_name", "小蜗助手"'));
    expect(gradle, contains('resValue "string", "app_name", "小蜗 Dev"'));
  });
}
