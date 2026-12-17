import 'package:flutter_test/flutter_test.dart';

import 'package:omi/env/legal_links.dart';
import 'package:omi/env/local_fork.dart';

void main() {
  group('legal document links', () {
    test('the local fork opens this project\'s own documents', () {
      final urls = legalDocumentUrls(localFork: true);

      expect(urls.termsOfService, 'https://xiaowozhushou.icu/terms/');
      expect(urls.privacyPolicy, 'https://xiaowozhushou.icu/privacy/');
    });

    test('an upstream build keeps the upstream documents', () {
      final urls = legalDocumentUrls(localFork: false);

      expect(urls.termsOfService, 'https://www.omi.me/pages/terms-of-service');
      expect(urls.privacyPolicy, 'https://www.omi.me/pages/privacy');
    });

    test('the build opens the documents this lane ships', () {
      final urls = buildLegalDocumentUrls;

      expect(urls, legalDocumentUrls(localFork: localFork));
      if (localFork) {
        expect(urls.termsOfService, contains('xiaowozhushou.icu'));
        expect(urls.privacyPolicy, contains('xiaowozhushou.icu'));
      } else {
        expect(urls.termsOfService, contains('omi.me'));
        expect(urls.privacyPolicy, contains('omi.me'));
      }
    });
  });
}
