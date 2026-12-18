/// The update channel of the local fork: reading the website's manifest, comparing it with the
/// running build, staying quiet when it fails and asking at most once a day.
///
/// Everything here is hermetic: the manifest is served by a fake HTTP client, the clock is
/// given and nothing touches the network.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/services/update/update_check_policy.dart';
import 'package:omi/services/update/update_check_result.dart';
import 'package:omi/services/update/update_checker.dart';
import 'package:omi/services/update/update_manifest.dart';
import 'package:omi/services/update/update_service.dart';

const String _manifestUrl = 'https://xiaowozhushou.icu/version.json';

String _manifestJson({
  String version = '0.1.0',
  int versionCode = 993,
  String apkUrl = 'https://github.com/HXhlx/XiaoWo/releases/download/v0.1.0/xiaowo-0.1.0.apk',
}) {
  return '{"version":"$version","versionCode":$versionCode,"apkUrl":"$apkUrl",'
      '"changelogUrl":"https://xiaowozhushou.icu/changelog/","releasedAt":"2026-12-17T08:00:00Z"}';
}

UpdateChecker _checkerThatAnswers(
  Future<http.Response> Function(http.Request request) handler, {
  Duration timeout = const Duration(seconds: 5),
}) {
  return UpdateChecker(
    manifestUrl: Uri.parse(_manifestUrl),
    client: MockClient((request) => handler(request)),
    timeout: timeout,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the manifest', () {
    test('reads the version, the build number and the download link', () {
      final manifest = UpdateManifest.tryParse(_manifestJson());
      expect(manifest, isNotNull);
      expect(manifest!.version, '0.1.0');
      expect(manifest.versionCode, 993);
      expect(manifest.apkUrl, endsWith('xiaowo-0.1.0.apk'));
      expect(manifest.changelogUrl, 'https://xiaowozhushou.icu/changelog/');
      expect(manifest.releasedAt, '2026-12-17T08:00:00Z');
      expect(manifest.hasDownload, isTrue);
      expect(manifest.downloadUri, Uri.parse(manifest.apkUrl));
    });

    test('a broken file is not a manifest', () {
      expect(UpdateManifest.tryParse(''), isNull);
      expect(UpdateManifest.tryParse('not json'), isNull);
      expect(UpdateManifest.tryParse('[]'), isNull);
      expect(UpdateManifest.tryParse('{"versionCode":1}'), isNull, reason: 'no version');
      expect(UpdateManifest.tryParse('{"version":"1.0.0"}'), isNull, reason: 'no build number');
      expect(UpdateManifest.tryParse('{"version":"1.0.0","versionCode":"abc"}'), isNull);
    });

    test('a build number may be written as a number or as text', () {
      expect(UpdateManifest.tryParse('{"version":"1.0.0","versionCode":7,"apkUrl":""}')!.versionCode, 7);
      expect(UpdateManifest.tryParse('{"version":"1.0.0","versionCode":"7","apkUrl":""}')!.versionCode, 7);
    });

    test('a manifest without a download link has nothing to open', () {
      final manifest = UpdateManifest.tryParse('{"version":"1.0.0","versionCode":7,"apkUrl":""}')!;
      expect(manifest.hasDownload, isFalse);
      expect(manifest.downloadUri, isNull);
    });
  });

  group('comparing with the running build', () {
    test('a larger build number is newer', () {
      final manifest = UpdateManifest.tryParse(_manifestJson(versionCode: 993))!;
      expect(manifest.isNewerThan(992), isTrue);
      expect(manifest.isNewerThan(993), isFalse);
      expect(manifest.isNewerThan(994), isFalse);
    });

    test('the build number is compared as a number, not as text', () {
      final manifest = UpdateManifest.tryParse(_manifestJson(versionCode: 1000))!;
      expect(manifest.isNewerThan(999), isTrue, reason: '1000 > 999, even as text');
    });
  });

  group('the check', () {
    test('a newer build is available', () async {
      final checker = _checkerThatAnswers(
        (_) async => http.Response(_manifestJson(versionCode: 993), 200),
      );
      final result = await checker.check(currentVersionCode: 992);
      expect(result, isA<UpdateAvailable>());
      expect((result as UpdateAvailable).manifest.version, '0.1.0');
    });

    test('the same build is not newer', () async {
      final checker = _checkerThatAnswers(
        (_) async => http.Response(_manifestJson(versionCode: 992), 200),
      );
      expect(await checker.check(currentVersionCode: 992), isA<UpdateUpToDate>());
    });

    test('a build the app has never seen is not newer', () async {
      final checker = _checkerThatAnswers(
        (_) async => http.Response(_manifestJson(versionCode: 5), 200),
      );
      expect(await checker.check(currentVersionCode: 992), isA<UpdateUpToDate>());
    });

    test('a website that is not there fails quietly', () async {
      final checker = _checkerThatAnswers(
        (_) async => throw const SocketExceptionStub('no network'),
      );
      final result = await checker.check(currentVersionCode: 992);
      expect(result, isA<UpdateCheckFailed>());
    });

    test('a bad status fails quietly', () async {
      final checker = _checkerThatAnswers((_) async => http.Response('not found', 404));
      expect(await checker.check(currentVersionCode: 992), isA<UpdateCheckFailed>());
    });

    test('a broken file fails quietly', () async {
      final checker = _checkerThatAnswers((_) async => http.Response('<html>oops</html>', 200));
      expect(await checker.check(currentVersionCode: 992), isA<UpdateCheckFailed>());
    });

    test('a slow website gives up instead of hanging', () async {
      final checker = _checkerThatAnswers(
        (_) async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          return http.Response(_manifestJson(), 200);
        },
        timeout: const Duration(milliseconds: 30),
      );
      final started = DateTime.now();
      final result = await checker.check(currentVersionCode: 992);
      expect(result, isA<UpdateCheckFailed>());
      expect(DateTime.now().difference(started), lessThan(const Duration(seconds: 5)));
    });
  });

  group('when the app asks', () {
    const policy = UpdateCheckPolicy();

    test('only the local fork has an update channel', () {
      expect(updateChannelAvailable(localFork: true), isTrue);
      expect(updateChannelAvailable(localFork: false), isFalse);
      expect(policy.isEnabled(localFork: false), isFalse);
    });

    test('the first start asks', () {
      expect(
        policy.shouldCheckAutomatically(localFork: true, lastCheckedAt: null, now: DateTime(2026, 12, 17)),
        isTrue,
      );
    });

    test('a build without an update channel never asks', () {
      expect(
        policy.shouldCheckAutomatically(localFork: false, lastCheckedAt: null, now: DateTime(2026, 12, 17)),
        isFalse,
      );
    });

    test('the same day asks once', () {
      final now = DateTime(2026, 12, 17, 10);
      expect(
        policy.shouldCheckAutomatically(
            localFork: true, lastCheckedAt: now.subtract(const Duration(hours: 2)), now: now),
        isFalse,
      );
      expect(
        policy.shouldCheckAutomatically(
            localFork: true, lastCheckedAt: now.subtract(const Duration(hours: 25)), now: now),
        isTrue,
      );
    });

    test('a clock that moved back does not make the app ask again', () {
      final now = DateTime(2026, 12, 17, 10);
      expect(
        policy.shouldCheckAutomatically(localFork: true, lastCheckedAt: now.add(const Duration(hours: 3)), now: now),
        isFalse,
      );
    });
  });

  group('the service', () {
    test('a build without an update channel does not ask the website', () async {
      var asked = false;
      final service = UpdateService(
        checker: _checkerThatAnswers((_) async {
          asked = true;
          return http.Response(_manifestJson(), 200);
        }),
        localForkBuild: false,
      );
      await service.checkOnStartupAndPrompt();
      expect(asked, isFalse);
    });

    test('the time of the last check is remembered', () async {
      SharedPreferences.setMockInitialValues({});
      await SharedPreferencesUtil.init();
      final service = UpdateService(
        checker: _checkerThatAnswers((_) async => http.Response(_manifestJson(), 200)),
        now: () => DateTime(2026, 12, 17, 10),
        localForkBuild: true,
      );
      await service.writeLastCheckAt(DateTime(2026, 12, 17, 10));
      expect(service.readLastCheckAt(), DateTime(2026, 12, 17, 10));
    });

    test('a check without a build number fails quietly', () async {
      final service = UpdateService(
        checker: _checkerThatAnswers((_) async => http.Response(_manifestJson(), 200)),
        localForkBuild: true,
      );
      // PackageInfo cannot be read outside a real app, and no build number was compiled in.
      final result = await service.checkNow();
      expect(result, isA<UpdateCheckFailed>());
    });
  });
}

/// A stand-in for a network that is not there.
class SocketExceptionStub implements Exception {
  const SocketExceptionStub(this.message);
  final String message;
  @override
  String toString() => 'SocketExceptionStub: $message';
}
