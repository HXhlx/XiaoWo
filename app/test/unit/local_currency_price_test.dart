import 'package:flutter_test/flutter_test.dart';
import 'package:omi/utils/billing_price.dart';
import 'package:omi/utils/storefront_region.dart';

// The offer page must show the string Stripe Checkout renders at the server-pinned locale.
void main() {
  test('USD and JPY render exactly as before', () {
    expect(formatBillingPrice(26991, 'usd'), 'US\$269.91');
    expect(formatBillingPrice(2999, 'USD'), 'US\$29.99');
    expect(formatBillingPrice(0, 'usd'), 'US\$0.00');
    expect(formatBillingPrice(43200, 'jpy'), '¥43,200');
  });

  test('local, zero-decimal and whole-hundreds currencies', () {
    expect(formatBillingPrice(20699, 'gbp'), '£206.99');
    expect(formatBillingPrice(24299, 'eur'), '€242.99');
    expect(formatBillingPrice(56900, 'mxn'), 'MX\$569.00');
    expect(formatBillingPrice(10999, 'aed'), 'AED 109.99');
    expect(formatBillingPrice(39000, 'krw'), '₩39,000');
    expect(formatBillingPrice(27990, 'clp'), 'CLP 27,990');
    expect(formatBillingPrice(1099000, 'huf'), 'HUF 10,990.00');
    expect(formatBillingPrice(99000, 'twd'), 'NT\$990.00');
    expect(formatBillingPrice(399900, 'isk'), 'ISK 3,999');
    expect(formatBillingPrice(11000000, 'ugx'), 'UGX 110,000');
  });

  test('device region is a two-letter code or nothing', () {
    expect(deviceStorefrontRegion('jp'), 'JP');
    expect(deviceStorefrontRegion('GB'), 'GB');
    expect(deviceStorefrontRegion('419'), isNull);
    expect(deviceStorefrontRegion(''), isNull);
  });
}
