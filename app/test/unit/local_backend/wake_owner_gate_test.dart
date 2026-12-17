import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/wake_owner_gate.dart';

void main() {
  group('cosine similarity', () {
    test('the same voice is 1 and a different one is 0', () {
      expect(cosineSimilarity([1, 0], [1, 0]), closeTo(1, 1e-9));
      expect(cosineSimilarity([1, 0], [0, 1]), closeTo(0, 1e-9));
      expect(cosineSimilarity([1, 0], [-1, 0]), closeTo(-1, 1e-9));
    });

    test('scale does not matter, only the direction', () {
      expect(cosineSimilarity([1, 0], [10, 0]), closeTo(1, 1e-9));
      expect(cosineSimilarity([3, 4], [6, 8]), closeTo(1, 1e-9));
    });

    test('vectors that cannot be compared are 0, never a match', () {
      expect(cosineSimilarity([1, 0], [1, 0, 0]), 0);
      expect(cosineSimilarity([], [1]), 0);
      expect(cosineSimilarity([0, 0], [1, 0]), 0);
    });
  });

  group('owner gate', () {
    test('the owner passes', () {
      final decision = evaluateOwnerGate(ownerEmbedding: [1, 0], windowEmbedding: [1, 0]);
      expect(decision.outcome, WakeGateOutcome.accepted);
      expect(decision.accepted, isTrue);
      expect(decision.similarity, closeTo(1, 1e-9));
    });

    test('somebody else is refused', () {
      final decision = evaluateOwnerGate(ownerEmbedding: [1, 0], windowEmbedding: [0, 1]);
      expect(decision.outcome, WakeGateOutcome.rejected);
      expect(decision.refused, isTrue);
      expect(decision.similarity, closeTo(0, 1e-9));
    });

    test('without an owner print nobody can be the owner yet', () {
      final decision = evaluateOwnerGate(ownerEmbedding: null, windowEmbedding: [1, 0]);
      expect(decision.outcome, WakeGateOutcome.notEnrolled);
      expect(decision.similarity, -1);
    });

    test('a missing embedding model refuses the wake without a verdict', () {
      final decision = evaluateOwnerGate(ownerEmbedding: [1, 0], windowEmbedding: null);
      expect(decision.outcome, WakeGateOutcome.unverifiable);
      expect(decision.accepted, isFalse);
    });

    test('two prints of different length cannot be compared', () {
      final decision = evaluateOwnerGate(ownerEmbedding: [1, 0], windowEmbedding: [1, 0, 0]);
      expect(decision.outcome, WakeGateOutcome.unverifiable);
    });

    test('the threshold is the boundary: at the bar passes, over it does not', () {
      final owner = [1.0, 0.0];
      // A voice at 60 degrees from the owner: cosine 0.62.
      final other = [0.62, math.sqrt(1 - 0.62 * 0.62)];
      final probe = evaluateOwnerGate(ownerEmbedding: owner, windowEmbedding: other);
      expect(probe.similarity, closeTo(0.62, 1e-9));
      final atBar = evaluateOwnerGate(
        ownerEmbedding: owner,
        windowEmbedding: other,
        threshold: probe.similarity,
      );
      expect(atBar.outcome, WakeGateOutcome.accepted);
      final overBar = evaluateOwnerGate(
        ownerEmbedding: owner,
        windowEmbedding: other,
        threshold: probe.similarity + 1e-9,
      );
      expect(overBar.outcome, WakeGateOutcome.rejected);
    });

    test('the house threshold is the documented default', () {
      expect(kWakeOwnerSimilarityThreshold, 0.62);
      final decision = evaluateOwnerGate(
        ownerEmbedding: [1, 0],
        windowEmbedding: [0.62, math.sqrt(1 - 0.62 * 0.62)],
      );
      expect(decision.threshold, kWakeOwnerSimilarityThreshold);
    });
  });
}
