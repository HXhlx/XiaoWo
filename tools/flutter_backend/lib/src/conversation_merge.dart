/// Upstream omi's "join a sync upload into a nearby conversation" rule
/// (owner decision 2026-12-10, Q3-notes D-B7-6).
///
/// Mirrors `backend/database/conversations.py` `get_closest_conversation_to_
/// timestamps` / `select_closest_conversation` / `eligible_merge_target`: a
/// recording whose [start, end] falls within ±[windowSeconds] (120) of an
/// existing conversation's [started_at, finished_at] joins that conversation
/// (the one with the smallest boundary difference wins); with no match a new
/// conversation is minted. Soft-deleted (`deleted`) or `v3_derived` rows are
/// never merge targets — a tombstone must not absorb audio that then vanishes.
///
/// The phone lanes carry their WAL's recording time (the filename's
/// `_<timerStart>` suffix / the on-device `started_at`), so this is applied to
/// capture time, not processing time.
library;

/// The bounds a candidate must satisfy to be eligible. [deleted] stands for a
/// soft-deleted (tombstone) row; [derived] for a `v3_derived` rollup.
class MergeCandidate {
  const MergeCandidate({
    required this.id,
    required this.startedAt,
    required this.finishedAt,
    this.deleted = false,
    this.derived = false,
  });

  final String id;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final bool deleted;
  final bool derived;

  /// Upstream `eligible_merge_target`: a real, non-derived, non-deleted row.
  bool get eligible => !deleted && !derived;
}

/// Selects the conversation a recording of [start]..[end] should join, or null
/// to mint a new one. Same selection as upstream `select_closest_conversation`:
/// among eligible rows whose `finished_at >= start - window` and whose
/// `started_at <= end + window`, pick the one whose nearer boundary is closest.
MergeCandidate? selectMergeTarget(
  Iterable<MergeCandidate> candidates, {
  required DateTime start,
  required DateTime end,
  Duration window = const Duration(seconds: 120),
}) {
  final startThreshold = start.subtract(window);
  final endThreshold = end.add(window);
  MergeCandidate? closest;
  var minDiff = double.infinity;
  for (final c in candidates) {
    if (!c.eligible) continue;
    final cEnd = c.finishedAt;
    if (cEnd != null && cEnd.isBefore(startThreshold)) continue; // finished too early
    if (c.startedAt.isAfter(endThreshold)) continue; // starts too late
    final diffStart = c.startedAt.difference(start).inMilliseconds.abs() / 1000.0;
    final diffEnd = cEnd == null ? double.infinity : cEnd.difference(end).inMilliseconds.abs() / 1000.0;
    final diff = diffStart < diffEnd ? diffStart : diffEnd;
    if (diff < minDiff) {
      minDiff = diff;
      closest = c;
    }
  }
  return closest;
}

/// The merged start/finish of a conversation that absorbs [start]..[end]: the
/// earlier start and the later finish. A null existing finish takes the
/// recording's finish when it is later.
({DateTime startedAt, DateTime finishedAt}) mergedBounds({
  required DateTime existingStart,
  required DateTime? existingFinish,
  required DateTime start,
  required DateTime end,
}) {
  final startedAt = existingStart.isBefore(start) ? existingStart : start;
  final currentFinish = existingFinish;
  final finishedAt = currentFinish == null || end.isAfter(currentFinish) ? end : currentFinish;
  return (startedAt: startedAt, finishedAt: finishedAt);
}

/// Settles a conversation's finish so it never precedes its stored transcript:
/// `finishedAt >= startedAt + max(segment end)` (D-B7c-2 remaining, B7d). The
/// client's reported `finished_at` can run a fraction of a second short of its
/// own segments (the tablet 此手机 A: 137.88 s vs a 138.72 s last end), which
/// breaks the invariant "the row covers every segment it holds". Returns the
/// later of the two; with no [segments] the finish is unchanged.
DateTime settleFinishedAt(DateTime startedAt, DateTime finishedAt, Iterable<double> segmentEnds) {
  var maxEnd = 0.0;
  for (final e in segmentEnds) {
    if (e > maxEnd) maxEnd = e;
  }
  final wanted = startedAt.add(Duration(milliseconds: (maxEnd * 1000).round()));
  return wanted.isAfter(finishedAt) ? wanted : finishedAt;
}
