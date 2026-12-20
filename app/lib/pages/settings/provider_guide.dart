import 'package:collection/collection.dart';
import 'package:flutter/material.dart';

import 'package:omi/backend/http/api/provider_settings.dart' as api;
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/local_backend/local_llm_models.dart' as llm;
import 'package:omi/pages/settings/provider_llm_picker.dart';
import 'package:omi/pages/settings/transcription/transcription_fields.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// First-run model setup: one screen that asks whether question answering and
/// summaries should run on this phone or through the reader's own cloud
/// provider.
///
/// The guide owns only the draft (which option, which local model), readiness
/// probes, download progress and the enabled state. It never writes provider
/// settings itself: the host supplies [onEnableLocal] and [onEnableCloud], and
/// an error they throw leaves the page in place with a retry.
class ProviderGuide extends StatefulWidget {
  const ProviderGuide({
    super.key,
    required this.settings,
    required this.catalog,
    required this.activeLlmIds,
    required this.isReady,
    required this.onEnableLocal,
    this.onCancelDownload,
    required this.onEnableCloud,
    required this.onContinue,
    required this.onSkip,
  });

  final api.ProviderSettings settings;
  final List<api.ProviderChannel> catalog;
  final List<String> activeLlmIds;
  final Future<bool> Function(String modelId) isReady;

  /// Downloads if needed and makes [modelId] the local LLM route. Throws on
  /// failure; the guide stays on the page and offers a retry.
  final Future<void> Function(String modelId, ValueChanged<double> onProgress) onEnableLocal;

  /// Asks the host to cancel the current local download. Returns true only
  /// while the round has not entered the irreversible save; false keeps the
  /// guide waiting (the short save step cannot be cancelled).
  final bool Function()? onCancelDownload;

  /// Stores the key if supplied and makes the cloud provider/model the LLM
  /// route. An empty [modelId] keeps the provider default. Throws on failure.
  final Future<void> Function(String providerId, String key, String modelId) onEnableCloud;

  final VoidCallback onContinue;
  final VoidCallback onSkip;

  @override
  State<ProviderGuide> createState() => _ProviderGuideState();
}

class _ProviderGuideState extends State<ProviderGuide> {
  late String _localModelId;
  bool _localSelected = true;
  bool _localReady = false;
  bool _localWasActiveRoute = false;
  bool _checkingReady = false;
  bool _submitting = false;
  bool _downloading = false;
  bool _cancelUnavailable = false;
  bool _cloudOpen = false;
  double _progress = 0;
  String? _error;
  bool _enabled = false;
  String _enabledProviderId = '';
  String _enabledModelId = '';

  int _readinessEpoch = 0;
  int _submitEpoch = 0;
  int _cloudEpoch = 0;

  bool get _canEdit => !_submitting;
  bool get _localDraftEnabled =>
      _localSelected &&
      _localReady &&
      _enabled &&
      _enabledProviderId == 'local-llm' &&
      _enabledModelId == _localModelId;
  bool get _cloudDraftEnabled =>
      !_localSelected && _enabled && _enabledProviderId.isNotEmpty && !_enabledProviderId.startsWith('local-');
  bool get _draftEnabled => _localDraftEnabled || _cloudDraftEnabled;

  int get _localBytes => llm.localLlmModelOrFallback(_localModelId).sizeBytes;

  @override
  void initState() {
    super.initState();
    final localAccount = widget.settings.account('local-llm');
    final storedModel = localAccount?.selectedModels['llm'] ?? '';
    _localModelId = llm.localLlmModel(storedModel) == null ? llm.kLocalLlmModels.first.id : storedModel;

    final route = widget.settings.routing['llm']?.primary ?? '';
    final active = widget.activeLlmIds;
    if (route.isNotEmpty && route != 'local-llm' && active.contains(route)) {
      _localSelected = false;
      _enabled = true;
      _enabledProviderId = route;
      _enabledModelId = widget.settings.account(route)?.selectedModels['llm'] ?? '';
    } else {
      // Even when routing says local-llm is active, the model directory may be
      // gone (#107): always probe the exact selected model before offering
      // "Enable" or the ready state.
      _localWasActiveRoute = route == 'local-llm' && active.contains('local-llm');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _checkReady();
      });
    }
  }

  @override
  void dispose() {
    // A download, save or probe that finishes after the reader left must not
    // apply to the guide or its route.
    _readinessEpoch++;
    _submitEpoch++;
    _cloudEpoch++;
    super.dispose();
  }

  Future<void> _checkReady() async {
    final id = _localModelId;
    final epoch = ++_readinessEpoch;
    if (mounted) {
      setState(() {
        _checkingReady = true;
        _localReady = false;
      });
    }
    try {
      final ready = await widget.isReady(id);
      if (!mounted || epoch != _readinessEpoch || id != _localModelId) return;
      setState(() {
        _checkingReady = false;
        _localReady = ready;
        if (ready && _localWasActiveRoute) {
          _enabled = true;
          _enabledProviderId = 'local-llm';
          _enabledModelId = id;
        }
      });
    } catch (_) {
      if (!mounted || epoch != _readinessEpoch || id != _localModelId) return;
      // A failed probe means "not ready"; the reader can still download or
      // leave with Skip.
      setState(() {
        _checkingReady = false;
        _localReady = false;
      });
    }
  }

  void _selectLocal() {
    if (!_canEdit || _localSelected) return;
    setState(() {
      _localSelected = true;
      _error = null;
    });
    // A downloaded local model must be recognised when the reader comes back
    // from the cloud draft; never reuse a stale answer or forget that the
    // original local route was the active one.
    _checkReady();
  }

  void _selectCloud() {
    if (!_canEdit) return;
    if (!_localSelected) {
      // Tapping the already selected cloud option is the way an enabled cloud
      // reader changes provider or model.
      if (_cloudDraftEnabled) _openCloudSetup();
      return;
    }
    // A local probe still in flight must not paint the cloud selection.
    _readinessEpoch++;
    setState(() {
      _localSelected = false;
      _checkingReady = false;
      _localReady = false;
      _error = null;
    });
  }

  Future<void> _changeLocalModel() async {
    if (!_canEdit) return;
    final picked = await showLocalLlmPicker(context, selectedId: _localModelId);
    if (!mounted || picked == null || picked == _localModelId) return;
    setState(() {
      _localModelId = picked;
      _localWasActiveRoute = false;
      _localReady = false;
      _error = null;
    });
    await _checkReady();
  }

  Future<void> _enableLocal() async {
    if (_submitting || _checkingReady) return;
    final id = _localModelId;
    final epoch = ++_submitEpoch;
    setState(() {
      _submitting = true;
      _downloading = !_localReady;
      _cancelUnavailable = false;
      _error = null;
      _progress = 0;
    });
    try {
      await widget.onEnableLocal(id, (p) {
        if (!mounted || epoch != _submitEpoch) return;
        // Once the download reports completion the host moves to registering
        // and saving; never paint a later registration tick as "downloading 0%".
        if (_progress >= 1) return;
        setState(() => _progress = p.clamp(0.0, 1.0));
      });
      if (!mounted || epoch != _submitEpoch) return;
      setState(() {
        _submitting = false;
        _downloading = false;
        _cancelUnavailable = false;
        _enabled = true;
        _localReady = true;
        _enabledProviderId = 'local-llm';
        _enabledModelId = id;
        _progress = 1;
      });
    } catch (_) {
      if (!mounted || epoch != _submitEpoch) return;
      final failedDuringSave = !_downloading || _progress >= 1;
      setState(() {
        _submitting = false;
        _downloading = false;
        _cancelUnavailable = false;
        // A finished download fails later while registering or saving; a real
        // download failure keeps the download wording.
        _error = failedDuringSave ? context.l10n.providerSaveFailed : context.l10n.providerModelDownloadFailed;
      });
    }
  }

  void _cancelDownload() {
    if (!_submitting || !_downloading) return;
    final cancel = widget.onCancelDownload;
    if (cancel == null) return;
    var allowed = false;
    try {
      allowed = cancel();
    } catch (_) {
      // A refused or failed cancel keeps the round running; never show it as
      // cancelled or successful.
      allowed = false;
    }
    if (!allowed) {
      if (mounted) setState(() => _cancelUnavailable = true);
      return;
    }
    // Drop this round: late progress, success or error must not activate or
    // move on after the reader cancelled.
    _submitEpoch++;
    if (!mounted) return;
    setState(() {
      _submitting = false;
      _downloading = false;
      _cancelUnavailable = false;
      _progress = 0;
      _error = null;
    });
  }

  Future<void> _openCloudSetup() async {
    if (_submitting || _cloudOpen) return;
    _cloudOpen = true;
    final epoch = ++_cloudEpoch;
    // Prefer the cloud route this guide last enabled; activeLlmIds may still
    // list several activated channels in catalog order.
    var provider = _enabledProviderId.startsWith('local-') ? '' : _enabledProviderId;
    if (provider.isEmpty) {
      final route = widget.settings.routing['llm']?.primary ?? '';
      if (route.isNotEmpty && !route.startsWith('local-') && widget.activeLlmIds.contains(route)) {
        provider = route;
      }
    }
    if (provider.isEmpty) {
      for (final id in widget.activeLlmIds) {
        if (!id.startsWith('local-')) {
          provider = id;
          break;
        }
      }
    }
    final activeIds = <String>[...widget.activeLlmIds];
    if (_enabledProviderId.isNotEmpty &&
        !_enabledProviderId.startsWith('local-') &&
        !activeIds.contains(_enabledProviderId)) {
      activeIds.add(_enabledProviderId);
    }
    try {
      await showOmiEditSheet<bool>(
        context: context,
        builder: (_) => _CloudConfigSheet(
          catalog: widget.catalog,
          settings: widget.settings,
          activeIds: activeIds,
          initialProviderId: provider,
          onSubmit: (choice) async {
            await widget.onEnableCloud(choice.providerId, choice.key, choice.modelId);
            if (!mounted || epoch != _cloudEpoch) return;
            setState(() {
              _localSelected = false;
              _localWasActiveRoute = false;
              _enabled = true;
              _enabledProviderId = choice.providerId;
              _enabledModelId = choice.modelId;
              _error = null;
            });
          },
        ),
      );
    } finally {
      _cloudOpen = false;
      // A sheet dismissed while its save was still in flight invalidates that
      // save's result: it must not switch the route or repaint the page.
      if (epoch == _cloudEpoch) _cloudEpoch++;
    }
  }

  void _startPrimary() {
    if (_submitting || _draftEnabled) return;
    if (_localSelected) {
      _enableLocal();
    } else {
      _openCloudSetup();
    }
  }

  void _skip() {
    if (_submitting) return;
    // Leaving invalidates any in-flight probe so a late result cannot apply.
    _submitEpoch++;
    _readinessEpoch++;
    widget.onSkip();
  }

  String _cloudProviderLabel() {
    for (final channel in widget.catalog) {
      if (channel.id == _enabledProviderId) return channel.label;
    }
    return _enabledProviderId;
  }

  String _primaryLabel(BuildContext context) {
    final l10n = context.l10n;
    if (_draftEnabled) return l10n.continueButton;
    if (_error != null) return l10n.retry;
    if (!_localSelected) return l10n.providerGuideCloudSetup;
    if (_localReady) return l10n.providerUseLocal;
    return '${l10n.providerGuideDownload} · ${providerDownloadSize(_localBytes)}';
  }

  String? _statusLabel(BuildContext context) {
    if (!_draftEnabled) return null;
    final l10n = context.l10n;
    if (_localSelected) return l10n.providerGuideReady;
    return '${l10n.providerGuideReady} · ${_cloudProviderLabel()}';
  }

  String? _statusDetail(BuildContext context) {
    if (!_localDraftEnabled) return null;
    return localLlmLabel(context, _enabledModelId);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final media = MediaQuery.of(context);
    // Short screens and large text get one scroll for body and actions, so
    // nothing is clipped and every control can be reached.
    final compact = media.size.height < 720 || media.textScaler.scale(1) > 1.3;
    final body = _buildBody(context, l10n, compact);
    final footer = _buildFooter(context, l10n);
    return SafeArea(
      key: const ValueKey('provider_guide'),
      top: false,
      child: compact
          ? SingleChildScrollView(
              padding: const EdgeInsets.only(top: OmiSpacing.md),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(OmiSpacing.lg, 0, OmiSpacing.lg, OmiSpacing.sm),
                    child: body,
                  ),
                  footer,
                ],
              ),
            )
          : LayoutBuilder(
              builder: (context, page) {
                final scrollFooter = page.maxHeight < 560;
                return Column(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(OmiSpacing.lg, OmiSpacing.md, OmiSpacing.lg, OmiSpacing.sm),
                        child: body,
                      ),
                    ),
                    if (scrollFooter)
                      ConstrainedBox(
                        constraints: BoxConstraints(maxHeight: page.maxHeight * 0.6),
                        child: SingleChildScrollView(child: footer),
                      )
                    else
                      footer,
                  ],
                );
              },
            ),
    );
  }

  Widget _buildBody(BuildContext context, AppLocalizations l10n, bool compact) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (!compact) ...[
              const Align(
                alignment: AlignmentDirectional.centerStart,
                child: _GuideIllustration(),
              ),
              const SizedBox(height: OmiSpacing.md),
            ],
            Text(l10n.providerGuideTitle, style: OmiType.title1),
            const SizedBox(height: OmiSpacing.xs),
            Text(
              l10n.providerGuideIntro,
              style: OmiType.subhead.copyWith(color: OmiColors.textTertiary),
            ),
            const SizedBox(height: OmiSpacing.lg),
            Container(
              decoration: BoxDecoration(
                color: OmiColors.surface1,
                borderRadius: OmiRadius.lgAll,
                border: Border.all(color: OmiColors.border),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  _ChoiceRow(
                    rowKey: const ValueKey('provider_guide_local'),
                    selected: _localSelected,
                    title: l10n.providerGuideLocal,
                    hint: l10n.providerGuideLocalHint,
                    onTap: _canEdit ? _selectLocal : null,
                  ),
                  if (_localSelected) _localModelRow(context),
                  Divider(height: 1, color: OmiColors.border),
                  _ChoiceRow(
                    rowKey: const ValueKey('provider_guide_cloud'),
                    selected: !_localSelected,
                    title: l10n.providerGuideCloud,
                    // The cloud explanation appears only once the reader
                    // chooses the cloud option.
                    hint: _localSelected ? null : l10n.providerGuideCloudHint,
                    onTap: _canEdit ? _selectCloud : null,
                  ),
                ],
              ),
            ),
            if (!compact) ...[
              const SizedBox(height: OmiSpacing.md),
              Text(
                l10n.providerGuideExample,
                style: OmiType.subhead.copyWith(color: OmiColors.textTertiary),
              ),
            ],
            if (!_draftEnabled)
              Padding(
                padding: const EdgeInsets.only(top: OmiSpacing.md),
                child: Text(
                  l10n.providerSetupHint,
                  style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildFooter(BuildContext context, AppLocalizations l10n) {
    final cancellable = _submitting &&
        _downloading &&
        !_draftEnabled &&
        widget.onCancelDownload != null &&
        _progress < 1 &&
        !_cancelUnavailable;
    final progressLabel = !_downloading || _progress >= 1
        ? l10n.saving
        : _progress <= 0
            ? l10n.preparingModel(localLlmLabel(context, _localModelId))
            : l10n.onDeviceDownloadingPercent((_progress * 100).round());
    return _Footer(
      enabled: _draftEnabled,
      submitting: _submitting,
      checking: _localSelected && _checkingReady && !_draftEnabled,
      progress: _progress,
      progressLabel: progressLabel,
      cancellable: cancellable,
      error: _error,
      primaryLabel: _primaryLabel(context),
      onPrimary: _draftEnabled ? widget.onContinue : _startPrimary,
      onSkip: _skip,
      onCancel: _cancelDownload,
      statusLabel: _statusLabel(context),
      statusDetail: _statusDetail(context),
    );
  }

  Widget _localModelRow(BuildContext context) {
    final l10n = context.l10n;
    final status = _checkingReady
        ? l10n.loading
        : _localReady
            ? l10n.providerModelDownloaded
            : l10n.providerOptionalDownloads;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 300 || MediaQuery.textScalerOf(context).scale(1) > 1.3;
        final change = OmiButton.tertiary(
          key: const ValueKey('provider_guide_change'),
          label: l10n.providerGuideChange,
          size: OmiButtonSize.compact,
          expand: compact,
          onPressed: _canEdit ? _changeLocalModel : null,
        );
        final name = Text(localLlmLabel(context, _localModelId), style: OmiType.subhead);
        final price = Wrap(
          spacing: OmiSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              providerDownloadSize(_localBytes),
              maxLines: 1,
              softWrap: false,
              style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
            ),
            Text(
              '· $status',
              style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
            ),
          ],
        );
        if (compact) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(OmiSpacing.md, 0, OmiSpacing.md, OmiSpacing.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                name,
                const SizedBox(height: 2),
                price,
                const SizedBox(height: OmiSpacing.xs),
                change,
              ],
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(OmiSpacing.md, 0, OmiSpacing.sm, OmiSpacing.sm),
          child: Row(
            children: [
              const SizedBox(width: 34),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    name,
                    const SizedBox(height: 2),
                    price,
                  ],
                ),
              ),
              const SizedBox(width: OmiSpacing.xs),
              change,
            ],
          ),
        );
      },
    );
  }
}

/// Low-emphasis text that still clears 4.5:1: tertiary in light mode, and
/// secondary on dark selected fills where tertiary gets too close to the row.
Color _footnoteColor(BuildContext context, {bool onSelected = false}) {
  if (onSelected && Theme.of(context).brightness == Brightness.dark) return OmiColors.textSecondary;
  return OmiColors.textTertiary;
}

class _ChoiceRow extends StatelessWidget {
  const _ChoiceRow({
    required this.rowKey,
    required this.selected,
    required this.title,
    required this.hint,
    required this.onTap,
  });

  final Key rowKey;
  final bool selected;
  final String title;
  final String? hint;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final semantics = [title, if (hint != null) hint!].join('. ');
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      checked: selected,
      enabled: onTap != null,
      onTap: onTap,
      label: semantics,
      child: ExcludeSemantics(
        child: Material(
          key: rowKey,
          color: selected ? OmiColors.surface2 : Colors.transparent,
          child: InkWell(
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: kOmiMinTapTarget),
              padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.md, vertical: OmiSpacing.sm),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                      size: 22,
                      color: selected ? OmiColors.textPrimary : OmiColors.textTertiary,
                    ),
                  ),
                  const SizedBox(width: OmiSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: OmiType.body),
                        if (hint != null) ...[
                          const SizedBox(height: 2),
                          Text(
                            hint!,
                            style: OmiType.footnote.copyWith(color: _footnoteColor(context, onSelected: selected)),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Footer extends StatelessWidget {
  const _Footer({
    required this.enabled,
    required this.submitting,
    required this.checking,
    required this.progress,
    required this.progressLabel,
    required this.cancellable,
    required this.error,
    required this.primaryLabel,
    required this.onPrimary,
    required this.onSkip,
    required this.onCancel,
    this.statusLabel,
    this.statusDetail,
  });

  final bool enabled;
  final bool submitting;
  final bool checking;
  final double progress;
  final String progressLabel;
  final bool cancellable;
  final String? error;
  final String primaryLabel;
  final VoidCallback onPrimary;
  final VoidCallback onSkip;
  final VoidCallback onCancel;
  final String? statusLabel;
  final String? statusDetail;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final busy = submitting || checking;
    return Container(
      padding: const EdgeInsets.fromLTRB(OmiSpacing.lg, OmiSpacing.sm, OmiSpacing.lg, OmiSpacing.md),
      decoration: BoxDecoration(
        color: OmiColors.surface0,
        border: Border(top: BorderSide(color: OmiColors.border)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: OmiSpacing.xs),
                child: Text(error!, style: OmiType.footnote.copyWith(color: OmiColors.danger)),
              ),
            if (enabled && statusLabel != null)
              Padding(
                padding: const EdgeInsets.only(bottom: OmiSpacing.xs),
                child: Row(
                  children: [
                    Icon(Icons.check_circle, size: 18, color: OmiColors.success),
                    const SizedBox(width: OmiSpacing.xs),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(statusLabel!, style: OmiType.subhead.copyWith(color: OmiColors.textPrimary)),
                          if (statusDetail != null)
                            Text(
                              statusDetail!,
                              style: OmiType.footnote.copyWith(color: OmiColors.textSecondary),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            if (submitting && !enabled)
              Container(
                key: const ValueKey('provider_cards_continue'),
                constraints: const BoxConstraints(minHeight: 48),
                padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.md, vertical: OmiSpacing.sm),
                decoration: BoxDecoration(
                  color: OmiColors.surface1,
                  borderRadius: OmiRadius.mdAll,
                  border: Border.all(color: OmiColors.border),
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LinearProgressIndicator(
                      key: const ValueKey('provider_models_progress'),
                      value: progress <= 0 ? null : progress,
                      minHeight: 4,
                    ),
                    const SizedBox(height: OmiSpacing.xxs),
                    Text(
                      progressLabel,
                      textAlign: TextAlign.center,
                      style: OmiType.footnote.copyWith(color: OmiColors.textSecondary),
                    ),
                  ],
                ),
              )
            else
              OmiButton(
                key: const ValueKey('provider_cards_continue'),
                label: primaryLabel,
                expand: true,
                maxLines: null,
                isLoading: false,
                onPressed: busy ? null : onPrimary,
              ),
            if (cancellable)
              OmiButton.secondary(
                key: const ValueKey('provider_guide_cancel_download'),
                label: l10n.cancel,
                expand: true,
                maxLines: null,
                onPressed: onCancel,
              )
            else if (!enabled)
              OmiButton.tertiary(
                key: const ValueKey('provider_cards_skip'),
                label: l10n.localOnboardingProvidersSkip,
                expand: true,
                maxLines: null,
                onPressed: submitting ? null : onSkip,
              ),
          ],
        ),
      ),
    );
  }
}

class _GuideIllustration extends StatelessWidget {
  const _GuideIllustration();

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: SizedBox(
        width: 170,
        height: 44,
        child: CustomPaint(
          painter: _GuidePainter(
            wave: OmiColors.textTertiary,
            note: OmiColors.textSecondary,
            check: OmiColors.textPrimary,
          ),
        ),
      ),
    );
  }
}

/// Short waveform turning into two note lines and a check: one decorative
/// mark, drawn with the active palette so it works in both appearances.
class _GuidePainter extends CustomPainter {
  const _GuidePainter({required this.wave, required this.note, required this.check});

  final Color wave;
  final Color note;
  final Color check;

  @override
  void paint(Canvas canvas, Size size) {
    final centerY = size.height * 0.52;
    final barPaint = Paint()
      ..color = wave.withValues(alpha: 0.7)
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round;
    const heights = [8.0, 18.0, 30.0, 22.0, 34.0, 14.0, 6.0];
    for (var i = 0; i < heights.length; i++) {
      final x = 6.0 + i * 7;
      canvas.drawLine(Offset(x, centerY - heights[i] / 2), Offset(x, centerY + heights[i] / 2), barPaint);
    }

    final linePaint = Paint()
      ..color = note
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    const lineStart = 66.0;
    final lineEnd = size.width - 46;
    canvas.drawLine(Offset(lineStart, centerY - 10), Offset(lineEnd, centerY - 10), linePaint);
    canvas.drawLine(Offset(lineStart, centerY + 12), Offset(lineEnd - 26, centerY + 12), linePaint);

    final checkCenter = Offset(size.width - 22, centerY);
    final checkPaint = Paint()
      ..color = check
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawCircle(checkCenter, 13, checkPaint);
    final path = Path()
      ..moveTo(checkCenter.dx - 5.5, checkCenter.dy)
      ..lineTo(checkCenter.dx - 1.5, checkCenter.dy + 4)
      ..lineTo(checkCenter.dx + 5.5, checkCenter.dy - 4);
    canvas.drawPath(path, checkPaint);
  }

  @override
  bool shouldRepaint(covariant _GuidePainter oldDelegate) =>
      oldDelegate.wave != wave || oldDelegate.note != note || oldDelegate.check != check;
}

class _CloudChoice {
  const _CloudChoice({required this.providerId, required this.key, required this.modelId});

  final String providerId;
  final String key;
  final String modelId;
}

/// Compact, real cloud configuration: only catalog channels that support LLM,
/// no unrelated provider page. The key stays in this sheet and is dropped when
/// it closes or the provider changes.
class _CloudConfigSheet extends StatefulWidget {
  const _CloudConfigSheet({
    required this.catalog,
    required this.settings,
    required this.activeIds,
    required this.initialProviderId,
    required this.onSubmit,
  });

  final List<api.ProviderChannel> catalog;
  final api.ProviderSettings settings;
  final List<String> activeIds;
  final String initialProviderId;
  final Future<void> Function(_CloudChoice choice) onSubmit;

  @override
  State<_CloudConfigSheet> createState() => _CloudConfigSheetState();
}

class _CloudConfigSheetState extends State<_CloudConfigSheet> {
  late final List<api.ProviderChannel> _providers;
  late final TextEditingController _keyController;
  late String _providerId;
  late String _modelId;
  late String _initialProviderId;
  late String _initialModelId;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _providers = widget.catalog
        .where((c) => !c.id.startsWith('local-') && c.id != 'custom' && c.capabilities.contains('llm'))
        .toList();
    final requested = _providers.where((c) => c.id == widget.initialProviderId).firstOrNull;
    final active = _providers.where((c) => widget.activeIds.contains(c.id)).map((c) => c.id).firstOrNull;
    _providerId = requested?.id ?? active ?? (_providers.isEmpty ? '' : _providers.first.id);
    _modelId = widget.settings.account(_providerId)?.selectedModels['llm'] ?? '';
    _initialProviderId = _providerId;
    _initialModelId = _modelId;
    _keyController = TextEditingController()..addListener(_onKeyChanged);
  }

  void _onKeyChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _keyController
      ..removeListener(_onKeyChanged)
      ..dispose();
    super.dispose();
  }

  bool get _dirty => _keyController.text.isNotEmpty || _providerId != _initialProviderId || _modelId != _initialModelId;

  bool get _active => widget.activeIds.contains(_providerId);

  api.ProviderChannel? get _channel {
    for (final c in _providers) {
      if (c.id == _providerId) return c;
    }
    return null;
  }

  List<String> get _models {
    final account = widget.settings.account(_providerId);
    final out = <String>[];
    void add(String value) {
      if (value.isNotEmpty && !out.contains(value)) out.add(value);
    }

    for (final model in _channel?.staticModels['llm'] ?? const <String>[]) {
      add(model);
    }
    for (final model in account?.discoveredModels['llm'] ?? const <String>[]) {
      add(model);
    }
    add(account?.selectedModels['llm'] ?? '');
    return out;
  }

  void _changeProvider(String id) {
    if (_submitting || id == _providerId) return;
    _keyController.clear();
    setState(() {
      _providerId = id;
      _modelId = widget.settings.account(id)?.selectedModels['llm'] ?? '';
      _error = null;
    });
  }

  Future<void> _submit() async {
    if (_submitting || _providerId.isEmpty) return;
    final key = _keyController.text.trim();
    if (!_active && key.isEmpty) {
      setState(() => _error = context.l10n.providerApiKeyHint);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      await widget.onSubmit(_CloudChoice(providerId: _providerId, key: key, modelId: _modelId));
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      // Keep the form and the reader's draft so they can retry themselves.
      setState(() {
        _submitting = false;
        _error = context.l10n.providerSaveFailed;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (_providers.isEmpty) {
      return OmiEditSheet(
        title: l10n.providerGuideCloudSetup,
        isDirty: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.providerNoActiveProviders, style: OmiType.subhead.copyWith(color: OmiColors.textSecondary)),
            const SizedBox(height: OmiSpacing.lg),
            OmiButton(label: l10n.close, expand: true, onPressed: () => Navigator.of(context).pop()),
          ],
        ),
      );
    }
    final form = _buildForm(context, l10n);
    if (_submitting) {
      // A save in flight cannot be cancelled: block back/scrim without showing
      // a discard prompt, and keep no close X until the request finishes.
      return PopScope(
        canPop: false,
        child: OmiSheetScaffold(
          title: l10n.providerGuideCloudSetup,
          showCloseButton: false,
          child: form,
        ),
      );
    }
    return OmiEditSheet(
      title: l10n.providerGuideCloudSetup,
      isDirty: _dirty,
      child: form,
    );
  }

  Widget _buildForm(BuildContext context, AppLocalizations l10n) {
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: OmiSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(l10n.providerGuideCloudHint, style: OmiType.footnote.copyWith(color: OmiColors.textTertiary)),
          const SizedBox(height: OmiSpacing.md),
          TranscriptionFieldLabel(l10n.provider),
          IgnorePointer(
            ignoring: _submitting,
            child: Opacity(
              opacity: _submitting ? 0.5 : 1,
              child: TranscriptionDropdown<String>(
                key: const ValueKey('provider_guide_cloud_provider'),
                value: _providerId,
                items: [
                  for (final provider in _providers)
                    DropdownMenuItem(value: provider.id, child: Text(provider.label, overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) {
                  if (v != null) _changeProvider(v);
                },
              ),
            ),
          ),
          const SizedBox(height: OmiSpacing.md),
          if (_active)
            Text(l10n.providerKeySaved, style: OmiType.subhead.copyWith(color: OmiColors.success))
          else ...[
            TranscriptionFieldLabel(l10n.providerApiKeyHint),
            TextField(
              key: const ValueKey('provider_guide_cloud_key'),
              controller: _keyController,
              enabled: !_submitting,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              style: OmiType.subhead,
              decoration: transcriptionInputDecoration(hint: l10n.providerApiKeyHint),
            ),
          ],
          const SizedBox(height: OmiSpacing.md),
          TranscriptionFieldLabel(l10n.modelLabel),
          IgnorePointer(
            ignoring: _submitting,
            child: Opacity(
              opacity: _submitting ? 0.5 : 1,
              child: TranscriptionDropdown<String>(
                key: const ValueKey('provider_guide_cloud_model'),
                value: _modelId.isEmpty ? '' : _modelId,
                items: [
                  DropdownMenuItem(
                    value: '',
                    child: Text(l10n.providerModelUseDefault, overflow: TextOverflow.ellipsis),
                  ),
                  for (final model in _models)
                    DropdownMenuItem(value: model, child: Text(model, overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) {
                  if (!_submitting && v != null) setState(() => _modelId = v);
                },
              ),
            ),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: OmiSpacing.sm),
              child: Text(_error!, style: OmiType.footnote.copyWith(color: OmiColors.danger)),
            ),
          const SizedBox(height: OmiSpacing.lg),
          Row(
            children: [
              Expanded(
                child: OmiButton.secondary(
                  key: const ValueKey('provider_guide_cloud_cancel'),
                  label: l10n.cancel,
                  expand: true,
                  maxLines: null,
                  onPressed: _submitting ? null : () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: OmiSpacing.sm),
              Expanded(
                child: OmiButton(
                  key: const ValueKey('provider_guide_cloud_confirm'),
                  label: l10n.providerGuideCloudSetup,
                  expand: true,
                  maxLines: null,
                  isLoading: _submitting,
                  onPressed: _submitting ? null : _submit,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
