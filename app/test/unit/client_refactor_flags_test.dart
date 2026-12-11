import 'package:flutter_test/flutter_test.dart';
import 'package:omi/services/experiments/client_refactor_flags.dart';

void main() {
  test('ClientRefactorFlags.serving is retired at its legacy/off default', () {
    expect(ClientRefactorFlags.serving, isFalse);
  });
}
