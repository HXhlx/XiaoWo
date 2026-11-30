import 'package:flutter_test/flutter_test.dart';

import 'package:omi/services/experiments/onboarding_setup_rating_prompt.dart';

// The setup page rollout was retired at its default-off behavior.

void main() {
  test('retired gate stays disabled without reading the store', () async {
    var reads = 0;
    final enabled = await OnboardingSetupRatingPromptGate.isEnabled(
      readFlag: (_) async {
        reads++;
        return true;
      },
    );
    expect(enabled, isFalse);
    expect(reads, 0);
  });
}
