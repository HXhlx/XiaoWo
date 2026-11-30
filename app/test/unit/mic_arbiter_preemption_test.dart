import 'package:flutter_test/flutter_test.dart';
import 'package:omi/services/mic/mic_arbiter.dart';

void main() {
  test('preemptible owner is stopped before the next owner starts', () async {
    final arbiter = MicArbiter();
    var preempted = 0;
    var available = 0;
    arbiter.registerPreemptible('wake', () async {
      preempted++;
      arbiter.release('wake');
    });
    arbiter.registerAvailable('wake', () async => available++);

    expect(await arbiter.tryAcquireAsync('wake'), isTrue);
    expect(await arbiter.tryAcquireAsync('mic'), isTrue);
    expect(preempted, 1);
    expect(arbiter.owner, 'mic');
    expect(available, 0, reason: 'preemption must not resume the low-priority owner');

    arbiter.release('mic');
    await Future<void>.delayed(Duration.zero);
    expect(available, 1);
  });

  test('a non-preemptible owner blocks the next owner', () async {
    final arbiter = MicArbiter();
    expect(await arbiter.tryAcquireAsync('conversation'), isTrue);
    expect(await arbiter.tryAcquireAsync('mic'), isFalse);
  });
}