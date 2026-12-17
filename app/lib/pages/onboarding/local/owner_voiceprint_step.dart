import 'dart:async';

import 'package:flutter/material.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/model_bootstrap.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';
import 'package:omi/local_backend/wake_kws_listener.dart';
import 'package:omi/pages/onboarding/widgets/onboarding_card.dart';
import 'package:omi/services/compliance/sensitive_consent_service.dart';
import 'package:omi/services/services.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// Records the owner's voiceprint: three read-aloud sentences, the local
/// CAM++ embedding computed from them, and a switch for the wake listener.
/// Skipping finishes onboarding with no voiceprint and wake disabled.
class OwnerVoiceprintStep extends StatefulWidget {
  const OwnerVoiceprintStep({
    super.key,
    required this.onDone,
    required this.onSkip,
    this.controller,
    this.modelReady,
    this.askConsent = false,
  });

  final Future<void> Function() onDone;
  final VoidCallback onSkip;
  final OwnerVoiceprintController? controller;

  /// Test seam for the downloaded-model check.
  final Future<bool> Function()? modelReady;

  /// Asks for the voiceprint consent even when a controller was injected.
  /// The default controller is the phone microphone, which always asks; a
  /// caller that brings its own source asks here.
  final bool askConsent;

  @override
  State<OwnerVoiceprintStep> createState() => _OwnerVoiceprintStepState();
}

class _OwnerVoiceprintStepState extends State<OwnerVoiceprintStep> {
  late final OwnerVoiceprintController _controller = widget.controller ??
      OwnerVoiceprintController(
        startMic: (onPcm) => ServiceManager.instance().mic.start(onByteReceived: onPcm),
        stopMic: () => ServiceManager.instance().mic.stop(),
      );
  bool _enableWake = true;
  bool _modelReady = false;
  bool _checkingModel = false;
  bool _saving = false;
  Timer? _modelPoll;

  List<String> get _prompts => [
        context.l10n.ownerVoiceprintPrompt1,
        context.l10n.ownerVoiceprintPrompt2,
        context.l10n.ownerVoiceprintPrompt3,
      ];

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onControllerChanged);
    _checkModel();
    // The provider step queued the on-device models; wait for the voiceprint
    // model instead of offering a second download button here.
    _modelPoll = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!_modelReady) _checkModel();
    });
  }

  @override
  void dispose() {
    _modelPoll?.cancel();
    _controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _checkModel() async {
    if (_checkingModel) return;
    _checkingModel = true;
    bool ready;
    try {
      ready = await (widget.modelReady ?? ownerVoiceprintModelReady)();
    } catch (_) {
      ready = false;
    } finally {
      _checkingModel = false;
    }
    if (ready) _modelPoll?.cancel();
    if (mounted) setState(() => _modelReady = ready);
  }

  Future<void> _finish() async {
    if (_saving) return;
    setState(() => _saving = true);
    final value = await _controller.finish();
    if (value == null) {
      setState(() => _saving = false);
      if (mounted && _controller.error != null) {
        OmiFeedback.error(context, context.l10n.ownerVoiceprintTooShort);
      }
      return;
    }
    await saveOwnerVoiceprint(value);
    SharedPreferencesUtil().ownerVoiceprintRecorded = true;
    await SharedPreferencesUtil().setKwsEnabled(_enableWake);
    // The wake word may have just been turned on: the listener follows the
    // switch without waiting for a restart.
    await WakeKwsRuntime.instance?.sync();
    if (mounted) await widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final saved = _controller.samples.length;
    return OnboardingStep(
      card: OnboardingCard(
        content: [
          Text(l10n.ownerVoiceprintTitle, style: OmiType.title1),
          const SizedBox(height: OmiSpacing.md),
          Text(l10n.ownerVoiceprintIntro, style: OmiType.subhead),
          const SizedBox(height: OmiSpacing.md),
          if (!_modelReady) ...[
            Text(l10n.ownerVoiceprintModelMissing, style: OmiType.footnote),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              ModelBootstrap.instance.current.value == null
                  ? l10n.providerModelNotDownloaded
                  : '${l10n.providerModelDownloading} '
                      '${(ModelBootstrap.instance.fraction.value * 100).round()}%',
              style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
            ),
          ] else ...[
            Text(
              key: ValueKey('voiceprint_prompt_${_controller.promptIndex}'),
              _prompts[_controller.promptIndex],
              style: OmiType.title3,
            ),
            const SizedBox(height: OmiSpacing.md),
            OmiButton(
              key: const ValueKey('voiceprint_record'),
              label: _controller.recording ? l10n.ownerVoiceprintStop : l10n.ownerVoiceprintRecord,
              variant: _controller.recording ? OmiButtonVariant.secondary : OmiButtonVariant.primary,
              expand: true,
              onPressed: _controller.saving
                  ? null
                  : () async {
                      if (_controller.recording) {
                        await _controller.stopRecording();
                      } else {
                        if (widget.controller == null || widget.askConsent) {
                          final granted = await SensitiveConsentService.instance.ensureConsent(
                            context,
                            SensitiveInfoType.voiceprint,
                          );
                          if (!granted || !mounted) return;
                        }
                        await _controller.startRecording();
                      }
                    },
            ),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              saved >= OwnerVoiceprintController.promptCount
                  ? l10n.ownerVoiceprintSaved
                  : l10n.ownerVoiceprintProgress(saved, OwnerVoiceprintController.promptCount),
              style: OmiType.footnote,
            ),
            const SizedBox(height: OmiSpacing.md),
            Row(
              children: [
                Expanded(child: Text(l10n.ownerVoiceprintEnableWake, style: OmiType.subhead)),
                OmiSwitch(
                  key: const ValueKey('voiceprint_enable_wake'),
                  value: _enableWake,
                  onChanged: (v) => setState(() => _enableWake = v),
                ),
              ],
            ),
            Text(l10n.ownerVoiceprintEnableWakeSubtitle, style: OmiType.footnote),
          ],
        ],
        footer: [
          const SizedBox(height: OmiSpacing.lg),
          OmiButton(
            key: const ValueKey('voiceprint_finish'),
            label: l10n.ownerVoiceprintFinish,
            expand: true,
            onPressed: saved < OwnerVoiceprintController.promptCount || _saving ? null : _finish,
          ),
          OmiButton.tertiary(
            key: const ValueKey('voiceprint_skip'),
            label: l10n.ownerVoiceprintSkip,
            expand: true,
            onPressed: widget.onSkip,
          ),
        ],
      ),
    );
  }
}
