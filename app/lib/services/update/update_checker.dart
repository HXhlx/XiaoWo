/// Reads the release manifest and decides whether the running build is out of date.
///
/// The check is deliberately dull: a short timeout, no retries, no exceptions. A network that is
/// not there, a website that is down and a file that is not JSON all end the same way: a failure
/// the caller can ignore.
library;

import 'dart:async';

import 'package:http/http.dart' as http;

import 'update_check_result.dart';
import 'update_manifest.dart';

/// Fetches `version.json` and compares it with the running build.
class UpdateChecker {
  UpdateChecker({
    required this.manifestUrl,
    http.Client? client,
    this.timeout = const Duration(seconds: 5),
  }) : _client = client;

  /// Where the manifest lives.
  final Uri manifestUrl;

  /// How long the request may take before it is given up on.
  final Duration timeout;

  final http.Client? _client;

  /// Checks the manifest against [currentVersionCode].
  ///
  /// Never throws. Returns [UpdateAvailable] when the published build is newer,
  /// [UpdateUpToDate] when it is not, and [UpdateCheckFailed] when the manifest could not be
  /// read for any reason.
  Future<UpdateCheckResult> check({required int currentVersionCode}) async {
    final client = _client ?? http.Client();
    try {
      final response = await client.get(manifestUrl).timeout(timeout);
      if (response.statusCode != 200) {
        return UpdateCheckFailed('HTTP ${response.statusCode}');
      }
      final manifest = UpdateManifest.tryParse(response.body);
      if (manifest == null) {
        return const UpdateCheckFailed('the manifest is not a valid version.json');
      }
      return manifest.isNewerThan(currentVersionCode) ? UpdateAvailable(manifest) : UpdateUpToDate(manifest);
    } on TimeoutException catch (error) {
      return UpdateCheckFailed(error);
    } catch (error) {
      return UpdateCheckFailed(error);
    } finally {
      if (_client == null) client.close();
    }
  }
}
