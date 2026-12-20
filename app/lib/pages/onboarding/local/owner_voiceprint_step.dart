import 'package:flutter/material.dart';

import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/model_bootstrap.dart';
import 'package:omi/local_backend/on_device_models.dart' show kOnDeviceModelSizeBytes;
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';
import 'package:omi/local_backend/wake_kws_listener.dart';
import 'package:omi/pages/onboarding/widgets/onboarding_card.dart';
import 'package:omi/pages/settings/provider_llm_picker.dart' show providerDownloadSize;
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
    this.bootstrap,
    this.apiClient,
    this.askConsent = false,
  });

  final Future<void> Function() onDone;
  final VoidCallback onSkip;
  final OwnerVoiceprintController? controller;

  /// Test seam for the downloaded-model check.
  final Future<bool> Function()? modelReady;

  /// Test seam; production uses [ModelBootstrap.instance].
  final ModelBootstrap? bootstrap;

  /// Test seam for the model activation report.
  final ProviderApi? apiClient;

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
  late final ModelBootstrap _bootstrap = widget.bootstrap ?? ModelBootstrap.instance;
  ProviderApi get _api => widget.apiClient ?? const ProviderApi();

  bool _enableWake = false;
  bool _modelReady = false;
  bool _wakeModelReady = false;
  bool _wakeModelChecked = false;
  bool _wakeModelProbeFailed = false;
  bool _checkingModel = false;
  bool _saving = false;
  bool _downloadingVoiceprint = false;
  bool _voiceprintDownloadFailed = false;
  bool _downloadingWake = false;
  bool _wakeDownloadFailed = false;

  List<String> get _prompts => [
        context.l10n.ownerVoiceprintPrompt1,
        context.l10n.ownerVoiceprintPrompt2,
        context.l10n.ownerVoiceprintPrompt3,
      ];

  int get _voiceprintModelBytes => kOnDeviceModelSizeBytes['local-diar'] ?? 0;
  int get _wakeModelBytes => kOnDeviceModelSizeBytes['local-kws'] ?? 0;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onControllerChanged);
    _bootstrap.current.addListener(_onBootstrapChanged);
    _bootstrap.fraction.addListener(_onBootstrapChanged);
    _enableWake = SharedPreferencesUtil().kwsEnabled;
    _checkModel();
    _checkWakeModel();
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    _bootstrap.current.removeListener(_onBootstrapChanged);
    _bootstrap.fraction.removeListener(_onBootstrapChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  void _onBootstrapChanged() {
    if (mounted) setState(() {});
  }

  Future<bool> _probeVoiceprintModel() async {
    try {
      return await (widget.modelReady ?? () => _bootstrap.isReady('local-diar'))();
    } catch (_) {
      return false;
    }
  }

  Future<void> _checkModel() async {
    if (_checkingModel) return;
    _checkingModel = true;
    bool ready;
    try {
      ready = await _probeVoiceprintModel();
    } finally {
      _checkingModel = false;
    }
    if (mounted) setState(() => _modelReady = ready);
  }

  Future<void> _checkWakeModel() async {
    bool ready;
    var probeFailed = false;
    try {
      ready = await _bootstrap.isReady('local-kws');
    } catch (_) {
      ready = false;
      probeFailed = true;
    }
    if (mounted) {
      setState(() {
        _wakeModelReady = ready;
        _wakeModelChecked = true;
        _wakeModelProbeFailed = probeFailed;
      });
    }
  }

  Future<void> _downloadVoiceprintModel() async {
    if (_downloadingVoiceprint) return;
    setState(() {
      _downloadingVoiceprint = true;
      _voiceprintDownloadFailed = false;
    });
    var succeeded = false;
    try {
      await _bootstrap.ensure(['local-diar'], apiClient: _api);
      succeeded = true;
    } catch (_) {
      if (mounted) {
        setState(() => _voiceprintDownloadFailed = true);
        OmiFeedback.error(context, context.l10n.providerModelDownloadFailed);
      }
    }
    if (!mounted) return;
    setState(() => _downloadingVoiceprint = false);
    if (succeeded) await _checkModel();
  }

  Future<void> _downloadWakeModel() async {
    if (_downloadingWake) return;
    setState(() {
      _downloadingWake = true;
      _wakeDownloadFailed = false;
    });
    var succeeded = false;
    try {
      await _bootstrap.ensure(['local-kws'], apiClient: _api);
      succeeded = true;
    } catch (_) {
      if (mounted) {
        setState(() => _wakeDownloadFailed = true);
        OmiFeedback.error(context, context.l10n.providerModelDownloadFailed);
      }
    }
    if (!mounted) return;
    setState(() => _downloadingWake = false);
    if (succeeded) await _checkWakeModel();
  }

  String _downloadProgressText(String channel, bool downloading, bool failed, String missingLabel) {
    if (downloading) {
      if (_bootstrap.current.value == channel) {
        return '${context.l10n.providerModelDownloading} '
            '${(_bootstrap.fraction.value * 100).round()}%';
      }
      return context.l10n.downloading;
    }
    return failed ? context.l10n.providerModelDownloadFailed : missingLabel;
  }

  Future<void> _finish() async {
    if (_saving) return;
    setState(() => _saving = true);
    final value = await _controller.finish();
    if (value == null) {
      if (!mounted) return;
      setState(() => _saving = false);
      if (_controller.error != null) {
        OmiFeedback.error(context, context.l10n.ownerVoiceprintTooShort);
      }
      return;
    }
    await saveOwnerVoiceprint(value);
    SharedPreferencesUtil().ownerVoiceprintRecorded = true;
    // Without the wake model there is nothing that could listen. Writing true
    // here would leave a switch on that quietly does nothing. A probe error or
    // a probe still in flight is not proof the existing setting is invalid, so
    // keep a prior true in those cases rather than silently disabling an
    // already-working wake.
    final existingWakeEnabled = SharedPreferencesUtil().kwsEnabled;
    final enableWake =
        _wakeModelReady ? _enableWake : ((_wakeModelProbeFailed || !_wakeModelChecked) && existingWakeEnabled);
    await SharedPreferencesUtil().setKwsEnabled(enableWake);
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
              l10n.onDeviceDownloadSize(providerDownloadSize(_voiceprintModelBytes)),
              style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
            ),
            if (_downloadingVoiceprint || _voiceprintDownloadFailed) ...[
              const SizedBox(height: OmiSpacing.xs),
              Text(
                _downloadProgressText(
                  'local-diar',
                  _downloadingVoiceprint,
                  _voiceprintDownloadFailed,
                  l10n.providerModelNotDownloaded,
                ),
                style: OmiType.footnote.copyWith(
                  color: _voiceprintDownloadFailed ? OmiColors.danger : OmiColors.textTertiary,
                ),
              ),
            ],
            const SizedBox(height: OmiSpacing.sm),
            OmiButton(
              key: const ValueKey('voiceprint_download_model'),
              label: _voiceprintDownloadFailed ? l10n.retry : l10n.ownerVoiceprintDownloadModel,
              expand: true,
              onPressed: _downloadingVoiceprint ? null : _downloadVoiceprintModel,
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
            if (_wakeModelReady) ...[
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
            ] else ...[
              Text(l10n.providerKwsToggle, style: OmiType.subhead),
              const SizedBox(height: OmiSpacing.xxs),
              Text(
                l10n.onDeviceDownloadSize(providerDownloadSize(_wakeModelBytes)),
                style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
              ),
              if (_downloadingWake || _wakeDownloadFailed) ...[
                const SizedBox(height: OmiSpacing.xs),
                Text(
                  _downloadProgressText(
                    'local-kws',
                    _downloadingWake,
                    _wakeDownloadFailed,
                    l10n.providerModelNotDownloaded,
                  ),
                  style: OmiType.footnote.copyWith(
                    color: _wakeDownloadFailed ? OmiColors.danger : OmiColors.textTertiary,
                  ),
                ),
              ],
              const SizedBox(height: OmiSpacing.xs),
              OmiButton.secondary(
                key: const ValueKey('voiceprint_download_wake'),
                label: _wakeDownloadFailed ? l10n.retry : l10n.download,
                expand: true,
                onPressed: _downloadingWake ? null : _downloadWakeModel,
              ),
            ],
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
