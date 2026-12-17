import 'package:flutter_test/flutter_test.dart';

import 'package:omi/env/legal_links.dart';
import 'package:omi/env/local_fork.dart';
import 'package:omi/providers/auth_provider.dart';

import '../support/test_browser.dart';

void main() {
  late TestBrowser browser;

  setUp(() {
    browser = TestBrowser()..install();
  });
  tearDown(() => browser.dispose());

  testWidgets('the consent links open the legal documents this build ships', (tester) async {
    final provider = AuthenticationProvider(initializeListeners: false);

    provider.openTermsOfService();
    provider.openPrivacyPolicy();
    await tester.pump();

    final urls = legalDocumentUrls(localFork: localFork);
    expect(browser.launches.map((launch) => launch.$1), [urls.termsOfService, urls.privacyPolicy]);
    for (final launch in browser.launches) {
      if (localFork) {
        expect(launch.$1, contains('xiaowozhushou.icu'));
      } else {
        expect(launch.$1, contains('omi.me'));
      }
    }
  });
}
