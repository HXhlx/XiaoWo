/// Gate for the onboarding "Setting up your Omi" page and its store-rating pre-prompt.
/// The rollout was retired at its default-off behavior, so the page stays invisible.
abstract final class OnboardingSetupRatingPromptGate {
  static Future<bool> isEnabled({Future<bool> Function(String key)? readFlag}) async => false;
}
