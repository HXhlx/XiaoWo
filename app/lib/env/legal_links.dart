import 'package:omi/env/local_fork.dart';

/// LOCAL ADAPT: the legal documents the app opens for the reader.
///
/// The 小蜗 build opens this project's own privacy policy and user agreement.
/// A build that is not the local fork keeps the upstream documents, so an
/// upstream build of this tree behaves exactly like upstream.
class LegalDocumentUrls {
  const LegalDocumentUrls({required this.termsOfService, required this.privacyPolicy});

  final String termsOfService;
  final String privacyPolicy;

  @override
  bool operator ==(Object other) =>
      other is LegalDocumentUrls && other.termsOfService == termsOfService && other.privacyPolicy == privacyPolicy;

  @override
  int get hashCode => Object.hash(termsOfService, privacyPolicy);

  @override
  String toString() => 'LegalDocumentUrls(terms: $termsOfService, privacy: $privacyPolicy)';
}

/// The 小蜗 documents: `website/terms/` and `website/privacy/`.
///
/// http, not https, on purpose: the site's TLS handshake is refused on the
/// way in (see website/README.md, "现在的状态"), so an https link does not
/// open. Switch both to https:// here once the certificate is reachable —
/// this is the only place the scheme is written down.
const LegalDocumentUrls localLegalDocumentUrls = LegalDocumentUrls(
  termsOfService: 'http://xiaowozhushou.icu/terms/',
  privacyPolicy: 'http://xiaowozhushou.icu/privacy/',
);

/// The upstream documents, for builds that are not the local fork.
const LegalDocumentUrls upstreamLegalDocumentUrls = LegalDocumentUrls(
  termsOfService: 'https://www.omi.me/pages/terms-of-service',
  privacyPolicy: 'https://www.omi.me/pages/privacy',
);

/// Pure decision seam: which legal documents a build links to.
LegalDocumentUrls legalDocumentUrls({required bool localFork}) =>
    localFork ? localLegalDocumentUrls : upstreamLegalDocumentUrls;

/// The documents this build links to.
LegalDocumentUrls get buildLegalDocumentUrls => legalDocumentUrls(localFork: localFork);
