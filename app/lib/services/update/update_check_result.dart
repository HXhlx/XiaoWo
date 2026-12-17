/// What an update check found.
///
/// The check never throws and never talks to the user on its own: it returns one of these and
/// the caller decides what to show. A failure is a normal outcome, not an error.
library;

import 'update_manifest.dart';

/// The outcome of an update check.
sealed class UpdateCheckResult {
  const UpdateCheckResult();
}

/// A newer build is published.
final class UpdateAvailable extends UpdateCheckResult {
  const UpdateAvailable(this.manifest);

  final UpdateManifest manifest;

  @override
  String toString() => 'UpdateAvailable(${manifest.version})';
}

/// The running build is the published one, or newer.
final class UpdateUpToDate extends UpdateCheckResult {
  const UpdateUpToDate(this.manifest);

  final UpdateManifest manifest;

  @override
  String toString() => 'UpdateUpToDate(${manifest.version})';
}

/// The manifest could not be read: no network, a timeout, a bad status or a broken file.
///
/// [reason] is the underlying error, kept for logs only. Nothing is shown to the user.
final class UpdateCheckFailed extends UpdateCheckResult {
  const UpdateCheckFailed([this.reason]);

  final Object? reason;

  @override
  String toString() => 'UpdateCheckFailed(\$reason)';
}
