import 'package:flutter_test/flutter_test.dart';

import 'package:omi/backend/schema/geolocation.dart';
import 'package:omi/services/phone_mic/phone_mic_location.dart';

Geolocation _fix(DateTime time) => Geolocation(
      latitude: 30.5728,
      longitude: 104.0668,
      accuracy: 10,
      time: time,
      captureSource: 'current_position',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => PhoneMicLocation.rememberForegroundFix(null));

  group('PhoneMicLocation begin', () {
    test('a backing capture resolution is returned for the recording', () async {
      final now = DateTime.utc(2026, 12, 11, 10);
      final want = _fix(now);
      final loc = PhoneMicLocation.reads(() async => want, now: () => now);
      expect(await loc.begin('rec-1'), want);
    });

    test('no permission / no fix resolves null and the recording still completes', () async {
      final reads = <String>[];
      final now = DateTime.utc(2026, 12, 11, 10);
      final loc = PhoneMicLocation.reads(() async {
        reads.add('read');
        return null;
      }, now: () => now);
      expect(await loc.begin('rec-1'), isNull);
      expect(reads, ['read'], reason: 'best-effort read ran once and returned empty');
    });

    test('a reader that throws still resolves null', () async {
      final loc = PhoneMicLocation.reads(() async => throw Exception('denied'), now: () => DateTime.utc(2026, 12, 11));
      expect(await loc.begin('rec-1'), isNull);
    });

    test('a cached foreground fix is reused inside 30 minutes', () async {
      var reads = 0;
      final now = DateTime.utc(2026, 12, 11, 10);
      final cached = _fix(now.subtract(const Duration(minutes: 5)));
      PhoneMicLocation.rememberForegroundFix(cached);
      final loc = PhoneMicLocation.reads(() async {
        reads++;
        return null;
      }, now: () => now);
      expect(await loc.begin('rec-1'), cached);
      expect(reads, 1, reason: 'cached fix means one empty foreground read, not a second');
    });

    test('a cached fix older than 30 minutes is not used', () async {
      final now = DateTime.utc(2026, 12, 11, 10);
      final old = _fix(now.subtract(const Duration(minutes: 31)));
      PhoneMicLocation.rememberForegroundFix(old);
      final loc = PhoneMicLocation.reads(() async => null, now: () => now);
      expect(await loc.begin('rec-1'), isNull);
    });

    test('a fresh captured fix replaces the cache for a later recording', () async {
      final now = DateTime.utc(2026, 12, 11, 10);
      PhoneMicLocation.rememberForegroundFix(_fix(now.subtract(const Duration(minutes: 20))));
      final fresh = _fix(now);
      final loc = PhoneMicLocation.reads(() async => fresh, now: () => now);
      expect(await loc.begin('rec-1'), fresh);
    });
  });
}
