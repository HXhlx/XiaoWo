import 'package:flutter_test/flutter_test.dart';

import 'package:omi/pages/shop/omi_shop.dart';

void main() {
  test('local fork Help & docs entries point at the usage docs', () {
    for (final source in ['onboarding_first_capture', 'onboarding_not_ordered', 'omi_connect_device']) {
      expect(
        omiShopUrl(source, localFork: true),
        Uri.parse('https://xiaowozhushou.icu/docs/'),
        reason: source,
      );
    }
  });

  test('upstream keeps the source-tagged store URL', () {
    for (final source in ['onboarding_first_capture', 'onboarding_not_ordered']) {
      expect(
        omiShopUrl(source, localFork: false),
        Uri.parse('https://xiaowozhushou.icu/?_ref=$source'),
        reason: source,
      );
    }
  });
}
