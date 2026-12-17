import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/wake_gate_engine.dart';
import 'package:omi/local_backend/wake_owner_gate.dart';

/// Fixture PCM. The gate never looks at the bytes: they stand in for the
/// audio around a wake word.
Uint8List fixtureWindow([int seconds = 3]) => Uint8List(16000 * 2 * seconds);

void main() {
  test('the owner\'s own wake starts the execution', () async {
    final accepted = <WakeGateDecision>[];
    final gate = WakeOwnerGate(
      embed: (_) async => [1, 0],
      loadOwner: () async => [1, 0],
      onAccepted: (decision) async => accepted.add(decision),
    );
    gate.noteListening();
    gate.noteWake();

    final decision = await gate.verify(fixtureWindow());

    expect(decision.outcome, WakeGateOutcome.accepted);
    expect(accepted, hasLength(1));
    expect(gate.phase, WakeGatePhase.accepted);
  });

  test('somebody else is refused, counted and never executed', () async {
    var count = 0;
    final refused = <WakeGateDecision>[];
    final executed = <WakeGateDecision>[];
    final gate = WakeOwnerGate(
      embed: (_) async => [0, 1],
      loadOwner: () async => [1, 0],
      onAccepted: (decision) async => executed.add(decision),
      onRejected: (decision) async => refused.add(decision),
      readRejectedCount: () => count,
      writeRejectedCount: (value) async => count = value,
    );

    final decision = await gate.verify(fixtureWindow());

    expect(decision.outcome, WakeGateOutcome.rejected);
    expect(refused, hasLength(1));
    expect(executed, isEmpty);
    expect(count, 1);
    expect(gate.rejectedCount, 1);
    expect(gate.phase, WakeGatePhase.rejected);
  });

  test('without an owner print every wake is refused and the reader is asked to enrol', () async {
    var count = 0;
    final refused = <WakeGateDecision>[];
    var embedded = false;
    final gate = WakeOwnerGate(
      embed: (_) async {
        embedded = true;
        return [1, 0];
      },
      loadOwner: () async => null,
      onRejected: (decision) async => refused.add(decision),
      readRejectedCount: () => count,
      writeRejectedCount: (value) async => count = value,
    );

    final decision = await gate.verify(fixtureWindow());

    expect(decision.outcome, WakeGateOutcome.notEnrolled);
    expect(refused, hasLength(1));
    expect(count, 1);
    // No owner print means no embedding is paid for.
    expect(embedded, isFalse);
  });

  test('a missing embedding model refuses the wake without counting it against anybody', () async {
    var count = 0;
    final refused = <WakeGateDecision>[];
    final gate = WakeOwnerGate(
      embed: (_) async => null,
      loadOwner: () async => [1, 0],
      onRejected: (decision) async => refused.add(decision),
      readRejectedCount: () => count,
      writeRejectedCount: (value) async => count = value,
    );

    final decision = await gate.verify(fixtureWindow());

    expect(decision.outcome, WakeGateOutcome.unverifiable);
    expect(refused, hasLength(1));
    expect(count, 0);
  });

  test('a failing embedding is a refusal, not a crash', () async {
    final gate = WakeOwnerGate(
      embed: (_) async => throw StateError('model missing'),
      loadOwner: () async => [1, 0],
    );

    final decision = await gate.verify(fixtureWindow());

    expect(decision.outcome, WakeGateOutcome.unverifiable);
    expect(gate.phase, WakeGatePhase.rejected);
  });

  test('the phases run listening, wake, verifying, then the outcome', () async {
    final gate = WakeOwnerGate(
      embed: (_) async => [1, 0],
      loadOwner: () async => [1, 0],
    );
    expect(gate.phase, WakeGatePhase.idle);
    gate.noteListening();
    expect(gate.phase, WakeGatePhase.listening);
    gate.noteWake();
    expect(gate.phase, WakeGatePhase.wakeDetected);
    await gate.verify(fixtureWindow());
    expect(gate.phase, WakeGatePhase.accepted);
  });
}
