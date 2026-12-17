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
/// https since M23: the site serves a Let's Encrypt certificate on 443 and
/// acme.sh renews it with no human in the loop (see website/README.md,
/// "现在的状态"). The scheme is written down in more than this file — the
/// update manifest, the app's help/developer links, website/version.json and
/// the website's own self-links — so flip them all in one pass.
const LegalDocumentUrls localLegalDocumentUrls = LegalDocumentUrls(
  termsOfService: 'https://xiaowozhushou.icu/terms/',
  privacyPolicy: 'https://xiaowozhushou.icu/privacy/',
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
