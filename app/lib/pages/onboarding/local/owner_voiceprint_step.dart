import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/device_voiceprint_source.dart';
import 'package:omi/local_backend/model_bootstrap.dart';
import 'package:omi/local_backend/on_device_models.dart' show kOnDeviceModelSizeBytes;
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';
import 'package:omi/local_backend/wake_kws_listener.dart';
import 'package:omi/pages/onboarding/widgets/onboarding_card.dart';
import 'package:omi/pages/settings/provider_llm_picker.dart' show providerDownloadSize;
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/services/compliance/sensitive_consent_service.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// Records the owner voiceprint: three read-aloud sentences, the local CAM++
/// embedding computed from them, and a switch for the wake listener.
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

  @override
  State<OwnerVoiceprintStep> createState() => _OwnerVoiceprintStepState();
}

class _OwnerVoiceprintStepState extends State<OwnerVoiceprintStep> with WidgetsBindingObserver {
  late final OwnerVoiceprintSource? _source =
      widget.controller == null ? OwnerVoiceprintSource(context.read<CaptureProvider?>()) : null;
  late final OwnerVoiceprintController _controller = widget.controller ??
      OwnerVoiceprintController(
        startMic: _source!.start,
        stopMic: _source!.stop,
      );
  bool get _ownsController => widget.controller == null;
  late final ModelBootstrap _bootstrap = widget.bootstrap ?? ModelBootstrap.instance;
  ProviderApi get _api => widget.apiClient ?? const ProviderApi();

  bool _enableWake = false;
  bool _modelReady = false;
  bool _wakeModelReady = false;
  bool _wakeModelChecked = false;
  bool _wakeModelProbeFailed = false;
  bool _voiceprintBusy = false;
  bool _wakeBusy = false;
  bool _saving = false;
  bool _voiceprintDownloadFailed = false;
  bool _wakeDownloadFailed = false;
  String? _lastBootstrapChannel;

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
    WidgetsBinding.instance.addObserver(this);
    _controller.addListener(_refresh);
    _bootstrap.current.addListener(_onBootstrapCurrentChanged);
    _bootstrap.fraction.addListener(_refresh);
    _enableWake = SharedPreferencesUtil().kwsEnabled;
    _lastBootstrapChannel = _bootstrap.current.value;
    // A download already in flight by another page owns the file check; do
    // not probe a partial file that could return ready too early.
    if (_bootstrap.current.value != 'local-diar') _checkModel();
    if (_bootstrap.current.value != 'local-kws') _checkWakeModel();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.removeListener(_refresh);
    _bootstrap.current.removeListener(_onBootstrapCurrentChanged);
    _bootstrap.fraction.removeListener(_refresh);
    // The controller releases its own mic and source on dispose.
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A system permission dialog only makes the app inactive. Only a real
    // background transition cancels this page's take.
    if (state != AppLifecycleState.paused && state != AppLifecycleState.detached) return;
    // Drops the take in progress: the sentences already taken stay, and the
    // take in flight is never counted.
    _controller.cancelRecording();
  }

  /// The controller state and the download progress both change what the
  /// page shows: one refresh serves both.
  void _refresh() {
    if (mounted) setState(() {});
  }

  void _onBootstrapCurrentChanged() {
    if (!mounted) return;
    final current = _bootstrap.current.value;
    final previous = _lastBootstrapChannel;
    _lastBootstrapChannel = current;
    if (current == 'local-diar') {
      if (!_voiceprintBusy) setState(() => _modelReady = false);
    } else if (previous == 'local-diar' && !_voiceprintBusy) {
      // Another page's download ended. Our own download owns its recheck.
      _checkModel();
    }
    if (current == 'local-kws') {
      if (!_wakeBusy) setState(() => _wakeModelReady = false);
    } else if (previous == 'local-kws' && !_wakeBusy) {
      _checkWakeModel();
    }
    setState(() {});
  }

  Future<bool> _probeVoiceprintModel() async {
    try {
      return await (widget.modelReady ?? () => _bootstrap.isReady('local-diar'))();
    } catch (_) {
      return false;
    }
  }

  /// Checks the voiceprint model. With [download] the model is fetched
  /// first and checked again afterwards, so one path owns the download and
  /// the re-check that follows it.
  Future<void> _checkModel({bool download = false}) async {
    if (_voiceprintBusy) return;
    // A download that is already running owns the file: never start a second.
    if (download && _bootstrap.current.value == 'local-diar') return;
    setState(() {
      _voiceprintBusy = true;
      if (download) _voiceprintDownloadFailed = false;
    });
    if (download) {
      try {
        await _bootstrap.ensure(['local-diar'], apiClient: _api);
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _voiceprintDownloadFailed = true;
          _voiceprintBusy = false;
        });
        OmiFeedback.error(context, context.l10n.providerModelDownloadFailed);
        return;
      }
      if (!mounted) return;
    }
    final ready = await _probeVoiceprintModel();
    if (!mounted) return;
    setState(() {
      // A partial file can already exist while another page owns the
      // download. Never unlock recording on it.
      _modelReady = ready && _bootstrap.current.value != 'local-diar';
      _voiceprintBusy = false;
    });
  }

  /// Checks the wake model, and with [download] fetches it first. A check
  /// never touches the wake preference itself: only the finish does.
  Future<void> _checkWakeModel({bool download = false}) async {
    if (_wakeBusy) return;
    // A download that is already running owns the file: never start a second.
    if (download && _bootstrap.current.value == 'local-kws') return;
    setState(() {
      _wakeBusy = true;
      if (download) _wakeDownloadFailed = false;
    });
    if (download) {
      try {
        await _bootstrap.ensure(['local-kws'], apiClient: _api);
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _wakeDownloadFailed = true;
          _wakeBusy = false;
        });
        OmiFeedback.error(context, context.l10n.providerModelDownloadFailed);
        return;
      }
      if (!mounted) return;
    }
    bool ready;
    var probeFailed = false;
    try {
      ready = await _bootstrap.isReady('local-kws');
    } catch (_) {
      ready = false;
      probeFailed = true;
    }
    if (!mounted) return;
    setState(() {
      _wakeModelReady = ready && _bootstrap.current.value != 'local-kws';
      _wakeModelChecked = true;
      _wakeModelProbeFailed = probeFailed;
      _wakeBusy = false;
    });
  }

  String _downloadProgressText(String channel, bool busy, bool failed, String missingLabel) {
    if (busy) {
      if (_bootstrap.current.value == channel) {
        return '${context.l10n.providerModelDownloading} '
            '${(_bootstrap.fraction.value * 100).round()}%';
      }
      return context.l10n.downloading;
    }
    return failed ? context.l10n.providerModelDownloadFailed : missingLabel;
  }

  String _errorText(String code) {
    final l10n = context.l10n;
    switch (code) {
      case OwnerVoiceprintController.errorTooShort:
        return l10n.ownerVoiceprintTooShort;
      case OwnerVoiceprintController.errorNoAudio:
        return l10n.voiceQuestionNoSpeech;
      case 'permission_denied':
        return l10n.onboardingMicrophoneRequired;
      case 'mic_busy':
        return l10n.voiceProfileRecordingInProgress;
      case OwnerVoiceprintController.errorRecordingFailed:
        return l10n.couldNotStartRecording;
      default:
        return l10n.processingFailed;
    }
  }

  Future<void> _finish() async {
    if (_saving) return;
    setState(() => _saving = true);
    final value = await _controller.finish();
    if (value == null) {
      if (!mounted) return;
      setState(() => _saving = false);
      final code = _controller.error;
      if (code != null) OmiFeedback.error(context, _errorText(code));
      return;
    }
    try {
      // The reader already consented: leaving the page mid-compute or
      // mid-write must not abandon the save or desync the wake setting.
      await saveOwnerVoiceprint(value);
      SharedPreferencesUtil().ownerVoiceprintRecorded = true;
      // Without the wake model there is nothing that could listen. An
      // unfinished or failed probe is not proof the old setting is invalid.
      final existingWakeEnabled = SharedPreferencesUtil().kwsEnabled;
      final enableWake =
          _wakeModelReady ? _enableWake : ((_wakeModelProbeFailed || !_wakeModelChecked) && existingWakeEnabled);
      await SharedPreferencesUtil().setKwsEnabled(enableWake);
      await WakeKwsRuntime.instance?.sync();
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      OmiFeedback.error(context, context.l10n.memoryReviewSaveFailed);
      return;
    }
    if (mounted) await widget.onDone();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final saved = _controller.samples.length;
    final voiceprintDownloading = _voiceprintBusy || _bootstrap.current.value == 'local-diar';
    final wakeDownloading = _wakeBusy || _bootstrap.current.value == 'local-kws';
    return OnboardingStep(
      card: OnboardingCard(
        content: [
          Text(l10n.ownerVoiceprintTitle, style: OmiType.title1),
          const SizedBox(height: OmiSpacing.md),
          Text(l10n.ownerVoiceprintIntro, style: OmiType.subhead),
          const SizedBox(height: OmiSpacing.xs),
          Text(
            key: const ValueKey('voiceprint_source'),
            (_source?.usesDevice ?? false) ? l10n.captureSourcePendant : l10n.captureSourcePhoneMic,
            style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
          ),
          const SizedBox(height: OmiSpacing.md),
          if (!_modelReady) ...[
            Text(l10n.ownerVoiceprintModelMissing, style: OmiType.footnote),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              l10n.onDeviceDownloadSize(providerDownloadSize(_voiceprintModelBytes)),
              style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
            ),
            if (voiceprintDownloading || _voiceprintDownloadFailed) ...[
              const SizedBox(height: OmiSpacing.xs),
              Text(
                key: const ValueKey('voiceprint_download_progress'),
                _downloadProgressText(
                  'local-diar',
                  voiceprintDownloading,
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
              onPressed: voiceprintDownloading ? null : () => _checkModel(download: true),
            ),
          ] else ...[
            Text(
              key: ValueKey('voiceprint_prompt_${_controller.promptIndex}'),
              _prompts[_controller.promptIndex],
              style: OmiType.title3,
            ),
            if (_controller.error != null) ...[
              const SizedBox(height: OmiSpacing.xs),
              Text(
                key: const ValueKey('voiceprint_error'),
                _errorText(_controller.error!),
                style: OmiType.footnote.copyWith(color: OmiColors.danger),
              ),
            ],
            const SizedBox(height: OmiSpacing.xs),
            Text(
              key: const ValueKey('voiceprint_take_hint'),
              '${l10n.secondsCount(_controller.minSampleSeconds)} - '
              '${l10n.secondsCount(_controller.maxSampleSeconds)}',
              style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
            ),
            if (_controller.recording) ...[
              const SizedBox(height: OmiSpacing.xs),
              Text(
                key: const ValueKey('voiceprint_record_progress'),
                l10n.secondsCount(_controller.recordedSeconds),
                style: OmiType.title3,
              ),
            ],
            const SizedBox(height: OmiSpacing.md),
            OmiButton(
              key: const ValueKey('voiceprint_record'),
              label: _controller.recording ? l10n.ownerVoiceprintStop : l10n.ownerVoiceprintRecord,
              variant: _controller.recording ? OmiButtonVariant.secondary : OmiButtonVariant.primary,
              expand: true,
              onPressed: _controller.saving || saved >= OwnerVoiceprintController.promptCount
                  ? null
                  : () async {
                      if (_controller.recording) {
                        await _controller.stopRecording();
                      } else {
                        // The step that owns the microphone asks first: the
                        // recording is the sensitive part, not the model.
                        if (widget.controller == null) {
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
              key: const ValueKey('voiceprint_take_progress'),
              l10n.ownerVoiceprintProgress(saved, OwnerVoiceprintController.promptCount),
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
              if (wakeDownloading || _wakeDownloadFailed) ...[
                const SizedBox(height: OmiSpacing.xs),
                Text(
                  _downloadProgressText(
                    'local-kws',
                    wakeDownloading,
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
                onPressed: wakeDownloading ? null : () => _checkWakeModel(download: true),
              ),
            ],
          ],
        ],
        footer: [
          const SizedBox(height: OmiSpacing.lg),
          OmiButton(
            key: const ValueKey('voiceprint_finish'),
            label: _controller.error == OwnerVoiceprintController.errorComputeFailed
                ? l10n.retry
                : l10n.ownerVoiceprintFinish,
            expand: true,
            onPressed: saved < OwnerVoiceprintController.promptCount || _saving ? null : _finish,
          ),
          OmiButton.tertiary(
            key: const ValueKey('voiceprint_skip'),
            label: l10n.ownerVoiceprintSkip,
            expand: true,
            onPressed: _saving
                ? null
                : () {
                    // The take in flight is dropped, never counted.
                    _controller.cancelRecording();
                    widget.onSkip();
                  },
          ),
        ],
      ),
    );
  }
}
