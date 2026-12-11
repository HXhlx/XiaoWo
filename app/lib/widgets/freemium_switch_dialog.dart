import 'dart:async';

import 'package:flutter/material.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/models/plan_storefront.dart';
import 'package:omi/backend/schema/gen/budget_choice_wire.g.dart';
import 'package:omi/backend/http/plan_storefront_api.dart';
import 'package:omi/backend/http/budget_choice_api.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/pages/on_device/free_cap_sheet.dart';
import 'package:omi/pages/on_device/on_device_at_cap_sheet.dart';
import 'package:omi/pages/on_device/on_device_settings_page.dart';
import 'package:omi/pages/on_device/on_device_setup_page.dart';
import 'package:omi/pages/settings/transcription_settings_page.dart';
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/providers/usage_provider.dart';
import 'package:omi/services/capture/free_tier_on_device_stt_flag.dart';
import 'package:omi/services/capture/freemium_threshold_tracker.dart';
import 'package:omi/services/capture/phone_transcription_choice.dart';
import 'package:omi/services/capture/stt_mode_resolver.dart';
import 'package:omi/services/experiments/free_tier_on_device_stt_gate.dart';
import 'package:omi/services/experiments/on_device_overflow_gate.dart';
import 'package:omi/services/freemium_transcription_service.dart';
import 'package:omi/services/on_device/on_device_transcription_controller.dart';
import 'package:omi/ui/prompts/prompt_queue.dart';
import 'package:omi/utils/analytics/registry/events.g.dart';
import 'package:omi/utils/analytics/registry/typed_events.dart';
import 'package:omi/utils/other/temp.dart';

/// Prompt id of the plans sheet offered when the Plus meter runs low.
const String kFreemiumPlansPromptId = 'freemium-plans';

/// Handler for freemium transcription switching
/// Decides when to offer the plans sheet; the sheet itself goes through [PromptQueue].
class FreemiumSwitchHandler {
  FreemiumSwitchHandler({PromptQueue? queue}) : _queue = queue ?? PromptQueue.instance;

  final FreemiumTranscriptionService _freemiumService = FreemiumTranscriptionService();
  final PromptQueue _queue;
  bool _wasEligible = false;

  FreemiumTranscriptionService get service => _freemiumService;

  /// Whether the Plus meter warning applies right now.
  bool _eligible(BuildContext context, CaptureProvider captureProvider) {
    if (!context.mounted) return false;
    final usage = context.read<UsageProvider>();
    if (!usage.showSubscriptionUI) return false;
    if (OnDeviceTranscriptionController.instance.storefrontActive && usage.isOutOfCredits) return true;
    if (freeCapEligible(usage)) return true;
    return FreemiumThresholdTracker.shouldShowPlusMeterPaywall(
      reached: captureProvider.freemiumThresholdReached,
      requiresUserAction: captureProvider.freemiumRequiresUserAction,
      plan: usage.subscription?.subscription.plan,
    );
  }

  /// Call on every capture change. Offers the plans sheet once per session, only when the meter
  /// actually crosses the threshold (not on every capture notification), and never over a recording:
  /// the sheet is queued, and [PromptQueue] holds it until capture stops. Returns true when it was
  /// queued.
  bool checkAndShowPaywall(BuildContext context, CaptureProvider captureProvider) {
    final eligible = _eligible(context, captureProvider);
    final crossed = eligible && !_wasEligible;
    _wasEligible = eligible;
    if (!crossed || _freemiumService.dialogShownThisSession) return false;

    _freemiumService.markDialogShown();
    return _queue.enqueue(
      kFreemiumPlansPromptId,
      PromptPriority.low,
      // Still relevant when it is finally shown (the plan may have changed meanwhile).
      canShowNow: () => _eligible(context, captureProvider),
      show: (promptContext) async {
        if (await _offerOnDevice(promptContext)) return;
        if (!promptContext.mounted) return;
        await _offerFreeCap(promptContext);
      },
    );
  }

  /// A free plan at this month's cloud cap that hasn't chosen the phone yet gets [showFreeCapSheet].
  static bool freeCapEligible(UsageProvider usage) {
    final subscription = usage.subscription;
    if (!usage.showSubscriptionUI || subscription == null) return false;
    final plan = subscription.subscription.plan;
    // Spent minutes only: not a blocked plan, a transient lookup failure, or an older server.
    if (plan.isPaid || plan.isUnknown || !SttModeResolver.wantsOnDevice(subscription.transcriptionAllowance)) {
      return false;
    }
    // Killed: the sheet's phone option is gone, so the ordinary plans offers stay in charge.
    if (!FreeTierOnDeviceSttFlag.isEnabled() || FreeTierOnDeviceSttGate.lastKnownKilled) return false;
    // A Custom STT the reader set up answers the sheet's question. The phone choice made automatically
    // at the cap does not: the sheet still offers the upgrade option, once a month.
    return !SharedPreferencesUtil().customSttConfig.isEnabled ||
        PhoneTranscriptionChoice.isPinned(SharedPreferencesUtil());
  }

  /// The free plan's at-cap sheet: this phone first. Returns true when it handled the prompt
  /// (including deciding to show nothing), false to fall through nothing.
  Future<bool> _offerFreeCap(BuildContext context) async {
    final usage = context.read<UsageProvider>();
    if (!freeCapEligible(usage)) return false;
    // Killed since the last read: fall through to nothing.
    if (await FreeTierOnDeviceSttFlag.killed()) return false;
    // Once a month per account: the cap sheet replaces the locked-row paywall, so it must not nag.
    final prefs = SharedPreferencesUtil();
    final now = DateTime.now().toUtc();
    final monthKey = 'freeCapSheetShown:${prefs.uid}';
    final month = '${now.year}-${now.month}';
    if (prefs.getString(monthKey) == month) return true;
    if (!context.mounted) return true;
    // Marked only now, with the sheet about to open in this frame: nothing above can burn the month.
    unawaited(prefs.saveString(monthKey, month));
    await _showFreeCapSheet(context, usage, source: 'free_cap');
    return true;
  }

  /// The free-cap sheet and what its choice opens. The upgrade choice was a purchase and is disabled;
  /// the sheet still offers transcribing on this phone.
  static Future<void> _showFreeCapSheet(BuildContext context, UsageProvider usage, {required String source}) async {
    final limit = usage.subscription?.transcriptionSecondsLimit ?? 0;
    final choice = await showFreeCapSheet(context, capMinutes: (limit / 60).round());
    const TypedEvents().emit(FreeCapSheetChoice(
      choice: choice == null
          ? FreeCapSheetChoiceChoice.dismissed
          : choice == FreeCapChoice.transcribeOnPhone
              ? FreeCapSheetChoiceChoice.transcribeOnPhone
              : FreeCapSheetChoiceChoice.upgrade,
    ));
    if (!context.mounted || choice != FreeCapChoice.transcribeOnPhone) return;
    await routeToPage(context, const TranscriptionSettingsPage(choosePhone: true));
  }

  /// Upgrade on a recording held by the free plan's monthly allowance. Upgrade is a purchase, so the
  /// held-recording upgrade is disabled; a free reader at the cap can still choose to transcribe on
  /// this phone.
  static Future<void> openHeldRecordingUpgrade(BuildContext context, {required String source}) async {
    final usage = context.read<UsageProvider>();
    if (!usage.showSubscriptionUI) return;
    if (freeCapEligible(usage) && !await FreeTierOnDeviceSttFlag.killed()) {
      if (context.mounted) await _showFreeCapSheet(context, usage, source: source);
    }
  }

  /// With the on-device flag on and this month's usage limit reached, offers transcribing on this phone before
  /// the plans sheet. Returns true when it handled the prompt.
  Future<bool> _offerOnDevice(BuildContext context) async {
    if (!context.read<UsageProvider>().isOutOfCredits || !await OnDeviceOverflowGate.read()) return false;
    if (!context.mounted) return false;
    final controller = OnDeviceTranscriptionController.instance;
    await controller.ensureLoaded();
    if (!context.mounted) return false;
    final storefront = await PlanStorefrontApi()
        .load(source: 'on_device_at_cap', trigger: 'usage_budget', locale: context.l10n.localeName);
    if (!context.mounted) return true;
    final data = storefront is ApiSuccess<PlanStorefront> ? storefront.data : null;
    final copy = data?.atCap;
    final api = BudgetChoiceApi();
    final record = copy == null ? null : await api.load();
    if (!context.mounted) return true;
    if (copy != null && record is! ApiSuccess<GeneratedBudgetChoiceResponse>) {
      return true;
    } // Hold, retry later; no local entitlement guess.
    if (record is ApiSuccess<GeneratedBudgetChoiceResponse> && !record.data.ask) {
      if (record.data.state == 'on_device') {
        await controller.updateSettings(controller.settings.copyWith(enabled: true));
      }
      return true;
    }
    var dontAskAgain = false;
    var current = record;
    OnDeviceAtCapChoice? choice;
    for (var ask = 0; ask < 2; ask++) {
      dontAskAgain = false;
      choice = await showOnDeviceAtCapSheet(context,
          liveHoursReturnOn: onDeviceUsageResetsOn(DateTime.now()),
          copy: copy,
          onDontAskAgain: (value) => dontAskAgain = value);
      if (!context.mounted || choice == null) return true;
      if (copy == null || current is! ApiSuccess<GeneratedBudgetChoiceResponse>) break;
      final saved = await api.save(
          current.data.period, choice == OnDeviceAtCapChoice.upgrade ? 'upgrade' : 'on_device', dontAskAgain);
      if (!context.mounted) return true;
      if (saved is ApiSuccess) break;
      if (!budgetPeriodChanged(saved) || ask == 1) return true;
      final reloaded = await api.load();
      if (!context.mounted || reloaded is! ApiSuccess<GeneratedBudgetChoiceResponse>) return true;
      current = reloaded;
      if (!reloaded.data.ask) {
        if (reloaded.data.state == 'on_device') {
          await controller.updateSettings(controller.settings.copyWith(enabled: true));
        }
        return true;
      }
    }
    if (choice == null) return true;
    switch (choice) {
      case OnDeviceAtCapChoice.transcribeOnPhone:
        await controller.updateSettings(controller.settings.copyWith(enabled: true));
        if (context.mounted && !controller.model.status.isInstalled) {
          await openOnDeviceSetup(context);
        }
      case OnDeviceAtCapChoice.upgrade:
        // Upgrade is a purchase and is disabled; the choice only dismisses.
        break;
    }
    return true;
  }

  /// Legacy method name for backward compatibility
  bool checkAndShowDialog(BuildContext context, CaptureProvider captureProvider) {
    return checkAndShowPaywall(context, captureProvider);
  }

  /// Clean up resources
  void dispose() {
    _freemiumService.onAutoSwitch = null;
    _queue.remove(kFreemiumPlansPromptId);
  }

  /// Reset for new session (call when recording starts)
  void resetSession() {
    _freemiumService.resetDialogShownFlag();
    _freemiumService.reset();
  }

  /// Reset just the dialog shown flag
  void resetDialogFlag() {
    _freemiumService.resetDialogShownFlag();
  }
}
