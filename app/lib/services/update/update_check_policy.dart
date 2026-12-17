/// When the app may look for a new build.
///
/// The local fork is the only build with an update channel: every other build keeps the store
/// upgrader and must not ask the website anything. The automatic check is throttled so a build
/// that is opened often does not ask on every start.
library;

/// Whether a build has an update channel at all.
///
/// Only the local fork has one: the store builds are updated by the store, and asking the
/// website about them would be wrong.
bool updateChannelAvailable({required bool localFork}) => localFork;

/// The update-check policy.
class UpdateCheckPolicy {
  const UpdateCheckPolicy({this.interval = const Duration(hours: 24)});

  /// How long to wait between two automatic checks.
  final Duration interval;

  /// Whether this build has an update channel at all.
  ///
  /// Only the local fork does: the store builds are updated by the store.
  bool isEnabled({required bool localFork}) => updateChannelAvailable(localFork: localFork);

  /// Whether an automatic check may run now.
  ///
  /// False for a build without an update channel, and false when the last check was less than
  /// [interval] ago. A clock that moved backwards counts as "checked recently": asking again
  /// would not help.
  bool shouldCheckAutomatically({
    required bool localFork,
    required DateTime? lastCheckedAt,
    required DateTime now,
  }) {
    if (!isEnabled(localFork: localFork)) return false;
    if (lastCheckedAt == null) return true;
    return now.difference(lastCheckedAt) >= interval;
  }
}
