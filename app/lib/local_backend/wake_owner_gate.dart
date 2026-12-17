import 'dart:math' as math;

/// What the owner gate decided about one wake window.
///
/// The gate answers one question only: is the voice in this window the owner?
/// It is not speaker labelling — that stays with the `local-diar` card — and
/// it does not change capture, transcription or diarization at all. It only
/// decides whether a wake may start an execution.
enum WakeGateOutcome {
  /// The window matches the owner's voiceprint.
  accepted,

  /// The window is somebody else.
  rejected,

  /// No owner voiceprint is enrolled. Nothing can be the owner yet, so the
  /// wake is refused and the reader is asked to enrol.
  notEnrolled,

  /// The window could not be turned into an embedding: the embedding model is
  /// missing, the window holds no speech, or the two vectors do not have the
  /// same length. Refused without a verdict — no execution, and no rejection
  /// counted against a person.
  unverifiable,
}

/// Cosine similarity threshold for the owner gate.
///
/// The house anchors live in `tools/flutter_backend/lib/src/voiceprints.dart`:
/// 0.85 is the "confident match" bar the local backend's owner rule uses, and
/// 0.4 is the floor under which a voice is only a near match the user has to
/// confirm. Both are calibrated on centroid-vs-centroid comparisons — a stored
/// speaker profile against a printed speaker cluster — where both sides are
/// averages over many seconds of speech.
///
/// The gate compares something weaker: one 2–4 s window (the wake word plus
/// the speech after it) against the owner's enrolled centroid. A single short
/// window is systematically less similar to the same person's centroid than
/// another centroid is, so the 0.85 bar is out of reach here, while anything
/// at or below 0.4 would auto-execute on a voice the local backend itself
/// would only ask the reader to confirm.
///
/// 0.62 sits between the two: high enough that an unrelated voice (which the
/// local backend's floor puts below 0.4) stays out, low enough that the owner
/// in a short, noisy window still gets through. It is a documented default,
/// not a measurement — [WakeOwnerGate] takes the threshold as a parameter so
/// it can be tuned against a real device without touching the call sites.
const double kWakeOwnerSimilarityThreshold = 0.62;

/// The outcome of one gate decision, with the numbers behind it.
class WakeGateDecision {
  const WakeGateDecision({
    required this.outcome,
    required this.similarity,
    required this.threshold,
  });

  final WakeGateOutcome outcome;

  /// The cosine similarity of the two embeddings, or -1 when no comparison
  /// happened (no owner print, or no embedding for the window).
  final double similarity;

  /// The bar [similarity] was measured against.
  final double threshold;

  /// True only for [WakeGateOutcome.accepted].
  bool get accepted => outcome == WakeGateOutcome.accepted;

  /// True for every outcome that must not start an execution.
  bool get refused => !accepted;

  @override
  String toString() => 'WakeGateDecision($outcome, similarity: $similarity, threshold: $threshold)';
}

/// Cosine similarity of two embeddings, in [-1, 1]. Zero for empty vectors or
/// vectors of different length: a comparison that cannot be made is not a
/// match.
double cosineSimilarity(List<double> a, List<double> b) {
  if (a.isEmpty || b.isEmpty || a.length != b.length) return 0;
  var dot = 0.0;
  var normA = 0.0;
  var normB = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
    normA += a[i] * a[i];
    normB += b[i] * b[i];
  }
  if (normA == 0 || normB == 0) return 0;
  final value = dot / (math.sqrt(normA) * math.sqrt(normB));
  if (!value.isFinite) return 0;
  return value.clamp(-1.0, 1.0);
}

/// Decides whether a wake window may start an execution.
///
/// Pure: no model, no file, no clock. The owner print is the normalized
/// embedding stored in `owner.json`; the window embedding is the embedding of
/// the audio around the wake word.
WakeGateDecision evaluateOwnerGate({
  required List<double>? ownerEmbedding,
  required List<double>? windowEmbedding,
  double threshold = kWakeOwnerSimilarityThreshold,
}) {
  if (ownerEmbedding == null || ownerEmbedding.isEmpty) {
    return WakeGateDecision(outcome: WakeGateOutcome.notEnrolled, similarity: -1, threshold: threshold);
  }
  if (windowEmbedding == null || windowEmbedding.isEmpty) {
    return WakeGateDecision(outcome: WakeGateOutcome.unverifiable, similarity: -1, threshold: threshold);
  }
  if (ownerEmbedding.length != windowEmbedding.length) {
    return WakeGateDecision(outcome: WakeGateOutcome.unverifiable, similarity: -1, threshold: threshold);
  }
  final similarity = cosineSimilarity(ownerEmbedding, windowEmbedding);
  final outcome = similarity >= threshold ? WakeGateOutcome.accepted : WakeGateOutcome.rejected;
  return WakeGateDecision(outcome: outcome, similarity: similarity, threshold: threshold);
}
