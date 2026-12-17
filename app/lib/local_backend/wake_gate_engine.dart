import 'dart:typed_data';

import 'package:omi/local_backend/wake_owner_gate.dart';

/// The owner gate's decision path: the state machine between a recognised
/// wake phrase and the execution it may start.
///
/// It owns no model and no file of its own — the embedding and the owner's
/// stored print are injected — so the whole decision path can be driven by
/// fixture PCM in a unit test, with no device and no downloaded model. The
/// gate never keeps the audio it judged, and its log carries no identity.

/// The states a wake goes through.
enum WakeGatePhase {
  /// Nothing is happening.
  idle,

  /// Audio is being watched for the wake phrase.
  listening,

  /// The phrase was recognised; a window is being collected.
  wakeDetected,

  /// The window's embedding is being computed and compared.
  verifying,

  /// The owner was recognised; the execution may start.
  accepted,

  /// The wake was refused; no execution starts.
  rejected,
}

/// Computes the speaker embedding of one wake window. Null when the model is
/// missing or the window holds no speech.
typedef WakeWindowEmbedder = Future<List<double>?> Function(Uint8List pcm16);

/// Loads the owner's stored embedding. Null when nothing is enrolled.
typedef WakeOwnerLoader = Future<List<double>?> Function();

/// The owner gate: the state machine between a recognised wake phrase and the
/// execution it may start.
///
/// It owns no model and no file of its own — the embedding and the owner
/// print are injected — so the whole decision path can be driven by fixture
/// PCM in a unit test, with no device and no downloaded model.
class WakeOwnerGate {
  WakeOwnerGate({
    required this.embed,
    required this.loadOwner,
    this.threshold = kWakeOwnerSimilarityThreshold,
    this.onAccepted,
    this.onRejected,
    this.log,
    this.readRejectedCount,
    this.writeRejectedCount,
  });

  /// The embedding of one window. Runs in a worker isolate (see
  /// `SherpaVoiceprintSurface.embed`), so the capture path never waits on it.
  final WakeWindowEmbedder embed;

  /// The owner's stored embedding, or null when nothing is enrolled.
  final WakeOwnerLoader loadOwner;

  final double threshold;

  /// Called after the owner's own wake was recognised.
  final Future<void> Function(WakeGateDecision decision)? onAccepted;

  /// Called after a wake was refused.
  final Future<void> Function(WakeGateDecision decision)? onRejected;

  /// Local-only log. It never receives audio, an embedding or an identity.
  final void Function(String event, Map<String, Object?> fields)? log;

  /// Reads the stored rejection count.
  final int Function()? readRejectedCount;

  /// Stores the rejection count.
  final Future<void> Function(int count)? writeRejectedCount;

  WakeGatePhase _phase = WakeGatePhase.idle;

  /// Where the last wake got to.
  WakeGatePhase get phase => _phase;

  /// The number of wakes refused because the speaker was not the owner (or
  /// because no owner was enrolled). A technical failure — no embedding
  /// model — is not counted against anybody.
  int get rejectedCount => readRejectedCount?.call() ?? 0;

  /// Notes that the wake phrase was recognised.
  void noteWake() {
    _phase = WakeGatePhase.wakeDetected;
  }

  /// Notes that audio is being watched.
  void noteListening() {
    _phase = WakeGatePhase.listening;
  }

  /// Verifies one wake window and decides whether it may start an execution.
  ///
  /// The order matters: the owner print is read first, so a build with no
  /// voiceprint refuses every wake without paying for an embedding, and the
  /// reader is asked to enrol rather than being told "not the owner".
  Future<WakeGateDecision> verify(Uint8List window) async {
    _phase = WakeGatePhase.verifying;
    final owner = await loadOwner();
    if (owner == null || owner.isEmpty) {
      return _refuse(
        WakeGateDecision(outcome: WakeGateOutcome.notEnrolled, similarity: -1, threshold: threshold),
        'no_owner_voiceprint',
      );
    }
    List<double>? windowEmbedding;
    try {
      windowEmbedding = await embed(window);
    } catch (e) {
      _log('embed_failed', {'error': e.toString()});
      windowEmbedding = null;
    }
    final decision = evaluateOwnerGate(
      ownerEmbedding: owner,
      windowEmbedding: windowEmbedding,
      threshold: threshold,
    );
    if (decision.accepted) {
      _phase = WakeGatePhase.accepted;
      _log('wake_accepted', {'similarity': decision.similarity});
      await onAccepted?.call(decision);
      return decision;
    }
    return _refuse(decision, decision.outcome == WakeGateOutcome.rejected ? 'not_owner' : 'not_verifiable');
  }

  /// Refuses a wake: counts it, logs it, and tells the caller.
  ///
  /// A technical failure (no embedding model, no speech in the window) is
  /// refused without being counted: it says nothing about who spoke.
  Future<WakeGateDecision> _refuse(WakeGateDecision decision, String reason) async {
    _phase = WakeGatePhase.rejected;
    final counted = decision.outcome == WakeGateOutcome.rejected || decision.outcome == WakeGateOutcome.notEnrolled;
    if (counted) await _countRejection();
    _log('wake_rejected', {'reason': reason, 'outcome': decision.outcome.name});
    await onRejected?.call(decision);
    return decision;
  }

  /// Counts a refused wake. The count is local state only: no audio, no
  /// identity, nothing that leaves the device.
  Future<void> _countRejection() async {
    final write = writeRejectedCount;
    if (write == null) return;
    final next = rejectedCount + 1;
    try {
      await write(next);
    } catch (e) {
      _log('reject_count_failed', {'error': e.toString()});
    }
  }

  void _log(String event, Map<String, Object?> fields) {
    final log = this.log;
    if (log == null) return;
    log(event, fields);
  }
}
