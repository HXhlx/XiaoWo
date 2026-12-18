/// The release manifest the website publishes at `version.json`.
///
/// The local fork has no store, so the app learns about new builds from this file:
/// ```json
/// {
///   "version": "0.1.0",
///   "versionCode": 993,
///   "apkUrl": "https://github.com/HXhlx/XiaoWo/releases/download/v0.1.0/xiaowo-0.1.0.apk",
///   "changelogUrl": "https://xiaowozhushou.icu/changelog/",
///   "releasedAt": "2026-12-17T08:00:00Z"
/// }
/// ```
///
/// [versionCode] is the Android build number of the published APK and is the only field the app
/// compares against the running build: a larger number means a newer build. [version] is what the
/// user reads, [apkUrl] is where the APK is downloaded from. The contract is written by
/// `scripts/release-xiaowo.sh`; see `.agent-brief/m19-report.md`.
library;

import 'dart:convert';

/// A parsed `version.json`.
class UpdateManifest {
  const UpdateManifest({
    required this.version,
    required this.versionCode,
    required this.apkUrl,
    this.changelogUrl,
    this.releasedAt,
  });

  /// The user-facing version, e.g. `0.1.0`.
  final String version;

  /// The published build number. Compared numerically against the running build.
  final int versionCode;

  /// The direct download link of the published APK. Empty when the build has no download yet.
  final String apkUrl;

  /// Where the release notes live. Optional.
  final String? changelogUrl;

  /// When the build was published (ISO-8601). Optional.
  final String? releasedAt;

  /// Where the changelog lives when the manifest does not name one.
  static const String defaultChangelogUrl = 'https://xiaowozhushou.icu/changelog/';

  /// Parses a `version.json` body. Returns null when the contract is broken: a body that is not
  /// JSON, not an object, or missing the version and the version code. A broken manifest is
  /// treated like a failed check, never like a crash.
  static UpdateManifest? tryParse(String body) {
    if (body.trim().isEmpty) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;

    final version = decoded['version'];
    if (version is! String || version.trim().isEmpty) return null;

    final versionCode = _asVersionCode(decoded['versionCode']);
    if (versionCode == null) return null;

    final apkUrl = decoded['apkUrl'];
    if (apkUrl is! String) return null;

    return UpdateManifest(
      version: version.trim(),
      versionCode: versionCode,
      apkUrl: apkUrl.trim(),
      changelogUrl: _asOptionalString(decoded['changelogUrl']),
      releasedAt: _asOptionalString(decoded['releasedAt']),
    );
  }

  /// The manifest as the JSON the website publishes.
  Map<String, Object?> toJson() => <String, Object?>{
        'version': version,
        'versionCode': versionCode,
        'apkUrl': apkUrl,
        'changelogUrl': changelogUrl ?? defaultChangelogUrl,
        'releasedAt': releasedAt ?? '',
      };

  /// Whether this build is newer than [currentVersionCode].
  bool isNewerThan(int currentVersionCode) => versionCode > currentVersionCode;

  /// Whether there is an APK to download. A manifest without one is a release note, not an update.
  bool get hasDownload => apkUrl.isNotEmpty;

  /// The download link, or null when there is none or it does not parse.
  Uri? get downloadUri {
    if (!hasDownload) return null;
    return Uri.tryParse(apkUrl);
  }

  /// Where the release notes are.
  Uri? get changelogUri {
    final url = changelogUrl ?? defaultChangelogUrl;
    if (url.isEmpty) return null;
    return Uri.tryParse(url);
  }

  static int? _asVersionCode(Object? value) {
    if (value is int) return value;
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  static String? _asOptionalString(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  @override
  String toString() => 'UpdateManifest(\$version, \$versionCode)';
}
