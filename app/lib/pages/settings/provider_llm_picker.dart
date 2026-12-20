import 'package:flutter/material.dart';

import 'package:omi/local_backend/local_llm_models.dart' as llm;
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// Friendly name for a registered local LLM model. Never shows the raw id.
///
/// The engine is part of the name only when it is not the default one, so the
/// first screen stays free of technical detail while a Cactus pick is still
/// distinguishable from the default Edge AI model.
String localLlmLabel(BuildContext context, String modelId) {
  final model = llm.localLlmModelOrFallback(modelId);
  final tier = model.contextSize == llm.kLocalLlmContextLarge
      ? context.l10n.providerModelStandard
      : context.l10n.providerModelLight;
  final engine = model.engine == llm.LocalLlmEngine.cactus ? ' · Cactus' : '';
  return 'Qwen3.5 $tier$engine';
}

/// Download size in decimal units, matching what the phone's storage and the
/// model registry report: 533 MB, 573 MB, 1.28 GB, 1.33 GB.
String providerDownloadSize(int bytes) {
  if (bytes >= 1000000000) {
    return '${(bytes / 1000000000).toStringAsFixed(2)} GB';
  }
  return '${(bytes / 1000000).round()} MB';
}

/// The local question-answering row on the provider cards: the picked model
/// (friendly name, never the raw id), its size and download state, and one
/// explicit action that downloads that exact model and switches the route.
class LocalLlmSettingsRow extends StatelessWidget {
  const LocalLlmSettingsRow({
    super.key,
    required this.selectedId,
    required this.ready,
    required this.active,
    required this.busy,
    required this.progress,
    required this.onPick,
    required this.onEnable,
  });

  /// The saved pick; empty means the registry default.
  final String selectedId;

  /// The picked model is on disk.
  final bool ready;

  /// Downloaded, routed and registered on the backend.
  final bool active;

  /// A download started from this row is running.
  final bool busy;

  /// Download progress for [busy]; null before the first tick.
  final double? progress;

  /// Opens the model picker for the current pick.
  final ValueChanged<String> onPick;

  /// Downloads and routes the exact [selectedId] model.
  final ValueChanged<String> onEnable;

  @override
  Widget build(BuildContext context) {
    final model = llm.localLlmModelOrFallback(selectedId);
    final status = ready
        ? (active ? context.l10n.providerGuideReady : context.l10n.providerNotEnabled)
        : context.l10n.providerModelNotDownloaded;
    return Padding(
      padding: const EdgeInsets.only(bottom: OmiSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.l10n.providerCapabilityLlm,
            style: OmiType.footnote.copyWith(color: OmiColors.textSecondary),
          ),
          const SizedBox(height: OmiSpacing.xxs),
          Material(
            color: OmiColors.surface2,
            borderRadius: OmiRadius.mdAll,
            child: InkWell(
              key: const ValueKey('provider_local_model_local-llm_llm'),
              borderRadius: OmiRadius.mdAll,
              onTap: busy ? null : () => onPick(selectedId),
              child: Container(
                constraints: const BoxConstraints(minHeight: kOmiMinTapTarget),
                padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.md, vertical: OmiSpacing.sm),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            localLlmLabel(context, model.id),
                            style: OmiType.body,
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${providerDownloadSize(model.sizeBytes)} · $status',
                            style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: OmiSpacing.sm),
                    ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: kOmiMinTapTarget, maxWidth: 96),
                      child: Text(
                        context.l10n.providerGuideChange,
                        textAlign: TextAlign.end,
                        softWrap: true,
                        style: OmiType.subhead.copyWith(color: OmiColors.textPrimary),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (busy) ...[
            const SizedBox(height: OmiSpacing.xs),
            LinearProgressIndicator(
              key: const ValueKey('provider_local_llm_progress'),
              value: progress,
              minHeight: 4,
            ),
          ] else if (!active || !ready) ...[
            const SizedBox(height: OmiSpacing.xs),
            OmiButton(
              key: const ValueKey('provider_local_llm_enable'),
              label: ready ? context.l10n.providerUseLocal : context.l10n.providerGuideDownload,
              variant: OmiButtonVariant.secondary,
              expand: true,
              maxLines: null,
              onPressed: () => onEnable(model.id),
            ),
          ],
        ],
      ),
    );
  }
}

/// Lets the reader change the local model. Returns `null` when nothing was
/// chosen, `''` for the default model (only when [includeDefault] is true), or
/// one of the four registered model ids.
Future<String?> showLocalLlmPicker(
  BuildContext context, {
  required String selectedId,
  bool includeDefault = false,
}) {
  return showOmiSheet<String>(
    context: context,
    title: context.l10n.providerCapabilityLlm,
    builder: (_) => _LocalLlmPickerSheet(
      selectedId: selectedId,
      includeDefault: includeDefault,
    ),
  );
}

class _LocalLlmPickerSheet extends StatefulWidget {
  const _LocalLlmPickerSheet({required this.selectedId, required this.includeDefault});

  final String selectedId;
  final bool includeDefault;

  @override
  State<_LocalLlmPickerSheet> createState() => _LocalLlmPickerSheetState();
}

class _LocalLlmPickerSheetState extends State<_LocalLlmPickerSheet> {
  late bool _light;
  late llm.LocalLlmEngine _engine;
  late bool _advanced;

  @override
  void initState() {
    super.initState();
    final model = llm.localLlmModelOrFallback(widget.selectedId);
    _light = model.contextSize == llm.kLocalLlmContextSmall;
    _engine = model.engine;
    // The disclosure starts open when the current pick already uses the
    // non-default engine, so its controls match the visible label.
    _advanced = model.engine != llm.LocalLlmEngine.edgeLlama;
  }

  String _idFor({required bool light, required llm.LocalLlmEngine engine}) {
    final size = light ? llm.kLocalLlmContextSmall : llm.kLocalLlmContextLarge;
    return llm.kLocalLlmModels.firstWhere((m) => m.contextSize == size && m.engine == engine).id;
  }

  String get _selectedId => _idFor(light: _light, engine: _engine);

  String _tierLabel(String name, String size) => '$name\u00A0$size';

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final lightBytes = llm.localLlmModelOrFallback(_idFor(light: true, engine: _engine)).sizeBytes;
    final standardBytes = llm.localLlmModelOrFallback(_idFor(light: false, engine: _engine)).sizeBytes;
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: OmiSpacing.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.includeDefault)
            Padding(
              padding: const EdgeInsets.only(bottom: OmiSpacing.xs),
              child: _Option(
                optionKey: const ValueKey('provider_llm_default'),
                selected: false,
                title: l10n.providerModelUseDefault,
                onTap: () => Navigator.of(context).pop(''),
              ),
            ),
          _Option(
            optionKey: const ValueKey('provider_llm_light'),
            selected: _light,
            title: _tierLabel(l10n.providerModelLight, '0.8B'),
            detail: providerDownloadSize(lightBytes),
            onTap: () => setState(() => _light = true),
          ),
          const SizedBox(height: OmiSpacing.xs),
          _Option(
            optionKey: const ValueKey('provider_llm_standard'),
            selected: !_light,
            title: _tierLabel(l10n.providerModelStandard, '2B'),
            detail: providerDownloadSize(standardBytes),
            note: l10n.providerModelMoreMemory,
            onTap: () => setState(() => _light = false),
          ),
          const SizedBox(height: OmiSpacing.sm),
          OmiSettingsRow(
            key: const ValueKey('provider_llm_advanced'),
            title: l10n.advanced,
            subtitle: l10n.providerModelEngine,
            trailing: Icon(
              _advanced ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
              color: OmiColors.textTertiary,
            ),
            onTap: () => setState(() => _advanced = !_advanced),
          ),
          if (_advanced) ...[
            const SizedBox(height: OmiSpacing.xs),
            _Option(
              optionKey: const ValueKey('provider_llm_edge'),
              selected: _engine == llm.LocalLlmEngine.edgeLlama,
              title: 'Edge AI',
              onTap: () => setState(() => _engine = llm.LocalLlmEngine.edgeLlama),
            ),
            const SizedBox(height: OmiSpacing.xs),
            _Option(
              optionKey: const ValueKey('provider_llm_cactus'),
              selected: _engine == llm.LocalLlmEngine.cactus,
              title: 'Cactus',
              onTap: () => setState(() => _engine = llm.LocalLlmEngine.cactus),
            ),
          ],
          const SizedBox(height: OmiSpacing.lg),
          Row(
            children: [
              Expanded(
                child: OmiButton.secondary(
                  key: const ValueKey('provider_llm_cancel'),
                  label: l10n.cancel,
                  expand: true,
                  maxLines: null,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: OmiSpacing.sm),
              Expanded(
                child: OmiButton(
                  key: const ValueKey('provider_llm_confirm'),
                  label: l10n.confirm,
                  expand: true,
                  maxLines: null,
                  onPressed: () => Navigator.of(context).pop(_selectedId),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Color _pickerFootnoteColor(BuildContext context, {bool onSelected = false}) {
  if (onSelected && Theme.of(context).brightness == Brightness.dark) return OmiColors.textSecondary;
  return OmiColors.textTertiary;
}

class _Option extends StatelessWidget {
  const _Option({
    required this.optionKey,
    required this.selected,
    required this.title,
    required this.onTap,
    this.detail,
    this.note,
  });

  final Key optionKey;
  final bool selected;
  final String title;
  final String? detail;
  final String? note;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final semantics = [title, if (detail != null) detail!, if (note != null) note!].join('. ');
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      checked: selected,
      enabled: true,
      onTap: onTap,
      label: semantics,
      child: ExcludeSemantics(
        child: Material(
          key: optionKey,
          color: selected ? OmiColors.surface2 : Colors.transparent,
          borderRadius: OmiRadius.mdAll,
          child: InkWell(
            borderRadius: OmiRadius.mdAll,
            onTap: onTap,
            child: Container(
              constraints: const BoxConstraints(minHeight: kOmiMinTapTarget),
              padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.md, vertical: OmiSpacing.sm),
              decoration: BoxDecoration(
                borderRadius: OmiRadius.mdAll,
                border: Border.all(color: selected ? OmiColors.textPrimary : OmiColors.border),
              ),
              child: Row(
                children: [
                  Icon(
                    selected ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    size: 22,
                    color: selected ? OmiColors.textPrimary : OmiColors.textTertiary,
                  ),
                  const SizedBox(width: OmiSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: OmiType.body),
                        if (detail != null)
                          Text(
                            detail!,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style:
                                OmiType.footnote.copyWith(color: _pickerFootnoteColor(context, onSelected: selected)),
                          ),
                        if (note != null)
                          Text(
                            note!,
                            style:
                                OmiType.footnote.copyWith(color: _pickerFootnoteColor(context, onSelected: selected)),
                          ),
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
