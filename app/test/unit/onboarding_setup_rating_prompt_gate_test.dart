import 'package:flutter_test/flutter_test.dart';

import 'package:omi/pages/onboarding/wrapper.dart';
import 'package:omi/services/experiments/onboarding_setup_rating_prompt.dart';

// The setup page rollout was retired at its default-off behavior.

void main() {
  test('retired gate stays disabled without reading the store', () async {
    var reads = 0;
    final enabled = await OnboardingSetupRatingPromptGate.isEnabled(readFlag: (_) async {
      reads++;
      return true;
    });
    expect(enabled, isFalse);
    expect(reads, 0);
  });

  test('flag off skips the setup page: knowledge graph goes straight to the completion screen', () {
    expect(
      OnboardingProgressStepsForTest.stepAfterKnowledgeGraph(setupPageEnabled: false),
      OnboardingProgressStepsForTest.completePage,
    );
    expect(
      OnboardingProgressStepsForTest.stepAfterKnowledgeGraph(setupPageEnabled: true),
      OnboardingProgressStepsForTest.setupPage,
    );
    expect(OnboardingProgressStepsForTest.steps, isNot(contains(OnboardingProgressStepsForTest.setupPage)),
        reason: 'the setup page is transitional: no progress dot, no back, not a resume point');
  });
}
