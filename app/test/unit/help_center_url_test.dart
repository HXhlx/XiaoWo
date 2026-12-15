import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/pages/settings/settings_destinations.dart';

void main() {
  test('help center points at this project site, never the upstream help host', () {
    // 2026-12-16 owner decision: upstream omi links must not appear in user-facing UI.
    for (final locale in [
      const Locale('de'),
      const Locale('zh'),
      const Locale('no'),
      const Locale('kn'),
      const Locale('en', 'US'),
    ]) {
      final url = helpCenterUrl(locale).toString();
      expect(url.startsWith('https://xiaowozhushou.icu/'), isTrue, reason: url);
      expect(url.contains('omi.me'), isFalse, reason: url);
    }
  });
}
