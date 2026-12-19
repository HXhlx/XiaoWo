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
///   * every locale's app title, ask/chat labels and firmware label name 小蜗,
///     and no locale ships an old brand token (including attached script and
///     locale-specific transliteration forms) except fixed hardware copy;
///   * Siri hint placeholders, the search example and brand names stay intact,
///     and Chinese text has no extra ASCII space next to 小蜗;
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

  test('every locale names the app 小蜗 and keeps old brand tokens out of UI copy', () {
    final arbs = _loadArbs();
    expect(arbs, isNotEmpty);
    const hardwareKeys = {'pairingTitleOmiGlass', 'connectOmiOmiGlass', 'updateOmiGlassFirmware'};
    const transliterations = {
      'ar': ['أومي'],
      'fa': ['اومی'],
      'hi': ['ओमी'],
      'kn': ['ಓಮಿ'],
    };
    final cyrillicOldBrand = {
      'sr': RegExp(r'(?<![А-Яа-яЁёІіЇїЄє])Оми'),
      'be': RegExp(r'(?<![А-Яа-яЁёІіЇїЄє])Омі'),
    };
    final asciiOldBrand = RegExp(r'(?<![A-Za-z])[Oo][Mm][Ii](?![A-Za-z])');
    final offenders = <String>[];
    for (final entry in arbs.entries) {
      final locale = entry.key;
      final arb = entry.value;
      expect(arb['appTitle'], '小蜗', reason: '$locale:appTitle must be 小蜗');
      for (final key in const ['askOmi', 'chatWithOmi', 'updateOmiFirmware']) {
        final value = arb[key];
        expect(
          value is String && value.contains('小蜗'),
          isTrue,
          reason: '$locale:$key must show 小蜗 (was $value)',
        );
      }
      for (final message in arb.entries) {
        if (message.key.startsWith('@') || message.value is! String) continue;
        var value = message.value as String;
        if (hardwareKeys.contains(message.key)) {
          value = value.replaceAll('Omi Glass', '').replaceAll('OmiGlass', '');
        }
        final hits = <String>[
          if (asciiOldBrand.hasMatch(value)) 'ASCII "${asciiOldBrand.firstMatch(value)!.group(0)}"',
          for (final token in transliterations[locale] ?? const <String>[])
            if (value.contains(token)) '"$token"',
          if (cyrillicOldBrand[locale]?.hasMatch(value) ?? false)
            '${cyrillicOldBrand[locale]!.firstMatch(value)!.group(0)}',
        ];
        if (hits.isNotEmpty) offenders.add('$locale:${message.key} (${hits.join(', ')}): $value');
      }
    }
    expect(offenders, isEmpty, reason: 'old brand tokens remain:\n${offenders.join('\n')}');
  });

  test('Siri hints keep placeholders, search example and brand names in every locale', () {
    final arbs = _loadArbs();
    expect(arbs, isNotEmpty);
    const rtlLocales = {'ar', 'fa', 'he', 'ur'};
    final offenders = <String>[];
    for (final entry in arbs.entries) {
      final locale = entry.key;
      final arb = entry.value;
      for (final key in const ['firstCaptureSiriTip', 'siriIndexSetting', 'siriShortcutsSetupHint']) {
        final value = arb[key];
        if (value is! String || !value.contains('小蜗')) {
          offenders.add('$locale:$key must mention 小蜗 (was $value)');
        }
      }
      final setup = arb['siriShortcutsSetupHint'];
      if (setup is! String ||
          RegExp(r'\{askPhrase\}').allMatches(setup).length != 1 ||
          RegExp(r'\{questionPhrase\}').allMatches(setup).length != 1) {
        offenders.add('$locale:siriShortcutsSetupHint must use each phrase placeholder once (was $setup)');
      }
      final search = arb['siriShortcutsSearchHint'];
      if (search is! String ||
          !search.startsWith(' ') ||
          search.startsWith('  ') ||
          RegExp(r'\{searchPhrase\}').allMatches(search).length != 1 ||
          !search.contains('{searchPhrase} for what I did today')) {
        offenders.add('$locale:siriShortcutsSearchHint lost its leading space or search example (was $search)');
      }
      final arrow = rtlLocales.contains(locale) ? '←' : '→';
      for (final key in const ['firstCaptureSiriTip', 'siriShortcutsSetupHint']) {
        final value = arb[key];
        if (value is! String || !value.contains(arrow)) {
          offenders.add('$locale:$key must use $arrow in its Shortcuts → Siri path (was $value)');
        }
      }
    }
    expect(offenders, isEmpty, reason: 'Siri hint regressions:\n${offenders.join('\n')}');
  });

  test('zh has no extra ASCII space between 小蜗 and Chinese characters', () {
    final zh = _loadArbs()['zh'];
    expect(zh, isNotNull);
    final extraSpace = RegExp(r'[\u4e00-\u9fff] +小蜗|小蜗 +[\u4e00-\u9fff]');
    expect(extraSpace.hasMatch('汉  小蜗'), isTrue);
    expect(extraSpace.hasMatch('小蜗  汉'), isTrue);
    expect(extraSpace.hasMatch('abc  小蜗'), isFalse);
    expect(extraSpace.hasMatch('123  小蜗'), isFalse);
    expect(extraSpace.hasMatch('小蜗  abc'), isFalse);
    expect(extraSpace.hasMatch('小蜗  123'), isFalse);
    final offenders = <String>[
      for (final message in zh!.entries)
        if (!message.key.startsWith('@') && message.value is String && extraSpace.hasMatch(message.value as String))
          '${message.key}: ${message.value}',
    ];
    expect(offenders, isEmpty, reason: 'extra space next to 小蜗 in zh:\n${offenders.join('\n')}');
  });

  test('Android dev/prod app_name are the 小蜗 names', () {
    final gradle = File('android/app/build.gradle').readAsStringSync();
    expect(gradle, contains('resValue "string", "app_name", "小蜗助手"'));
    expect(gradle, contains('resValue "string", "app_name", "小蜗 Dev"'));
  });
}
