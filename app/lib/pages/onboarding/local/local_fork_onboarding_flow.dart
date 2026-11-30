import 'package:flutter/material.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/home/page.dart';
import 'package:omi/pages/onboarding/ai_consent_widget.dart';
import 'package:omi/pages/onboarding/local/owner_voiceprint_step.dart';
import 'package:omi/pages/onboarding/widgets/onboarding_step_layout.dart';
import 'package:omi/pages/settings/provider_cards_page.dart';
import 'package:omi/services/onboarding_sync_runtime.dart';
import 'package:omi/services/wake/wake_word_listener.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:omi/utils/other/temp.dart';

typedef PrivacyStepBuilder = Widget Function(VoidCallback onAgree);
typedef ProviderStepBuilder = Widget Function(VoidCallback onDone);
typedef VoiceprintStepBuilder = Widget Function(Future<void> Function() onDone, VoidCallback onSkip);

/// LOCAL ADAPT: the account-free build's first run. Three pages — privacy
/// consent, provider cards, owner voiceprint — then Home. Upstream builds keep
/// OnboardingWrapper.
class LocalForkOnboardingFlow extends StatefulWidget {
  const LocalForkOnboardingFlow({
    super.key,
    this.privacyStep,
    this.providerStep,
    this.voiceprintStep,
    this.onComplete,
  });

  final PrivacyStepBuilder? privacyStep;
  final ProviderStepBuilder? providerStep;
  final VoiceprintStepBuilder? voiceprintStep;

  /// Test seam: when set, replaces the real completion side effects.
  final Future<void> Function()? onComplete;

  @override
  State<LocalForkOnboardingFlow> createState() => _LocalForkOnboardingFlowState();
}

class _LocalForkOnboardingFlowState extends State<LocalForkOnboardingFlow> {
  static const _key = 'localOnboarding/step';
  late int _step = _restoreStep();

  int _restoreStep() {
    final saved = SharedPreferencesUtil().getInt(_key, defaultValue: 0);
    if (saved < 0 || saved > 2) return 0;
    return saved;
  }

  void _go(int step) {
    SharedPreferencesUtil().saveInt(_key, step);
    setState(() => _step = step);
  }

  Future<void> _complete() async {
    final complete = widget.onComplete;
    if (complete != null) {
      await complete();
      return;
    }
    await OnboardingSyncRuntime.enqueue(completed: true);
    SharedPreferencesUtil().onboardingCompleted = true;
    SharedPreferencesUtil().permissionsCompleted = true;
    SharedPreferencesUtil().remove(_key);
    await WakeWordListener.instance.refresh();
    if (mounted) routeToPage(context, const HomePageWrapper(), replace: true);
  }

  void _agree() {
    SharedPreferencesUtil().aiConsentGiven = true;
    _go(1);
  }

  @override
  Widget build(BuildContext context) {
    final privacy = widget.privacyStep?.call(_agree) ??
        AiConsentWidget(
          showUseDifferentAccount: false,
          onAgree: _agree,
          onUseDifferentAccount: () async {},
        );
    final providers = widget.providerStep?.call(() => _go(2)) ?? _providersStep();
    final voiceprint = widget.voiceprintStep?.call(_complete, () => _complete()) ??
        OwnerVoiceprintStep(onDone: _complete, onSkip: _complete);

    return PopScope(
      canPop: _step == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _step > 0) _go(_step - 1);
      },
      child: Scaffold(
        backgroundColor: OmiColors.surface0,
        body: switch (_step) {
          0 => privacy,
          1 => providers,
          _ => voiceprint,
        },
      ),
    );
  }

  Widget _providersStep() {
    return OnboardingStepLayout(
      reserveHeader: true,
      progress: _dots(1),
      onBack: () => _go(0),
      child: Column(
        children: [
          const Expanded(child: ProviderCardsView(embedded: true)),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.lg, vertical: OmiSpacing.xs),
              child: OmiButton.tertiary(
                key: const ValueKey('local_onboarding_providers_skip'),
                label: context.l10n.localOnboardingProvidersSkip,
                expand: true,
                onPressed: () => _go(2),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dots(int current) => Semantics(
        label: context.l10n.onboardingStepOf(current + 1, 3),
        excludeSemantics: true,
        child: SizedBox(
          height: kOmiMinTapTarget,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < 3; i++)
                AnimatedContainer(
                  duration: OmiMotion.of(context).quick,
                  margin: const EdgeInsets.symmetric(horizontal: OmiSpacing.xxs),
                  width: i == current ? 12 : 8,
                  height: i == current ? 12 : 8,
                  decoration: BoxDecoration(
                    color: i <= current ? OmiColors.textPrimary : OmiColors.textTertiary,
                    shape: BoxShape.circle,
                  ),
                ),
            ],
          ),
        ),
      );
}
