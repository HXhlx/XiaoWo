import 'package:flutter/material.dart';

import 'package:omi/local_backend/wake_word.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// Edits the wake phrase as a display name plus the pinyin tokens the local
/// zipformer spotter matches. Presets fill both; a custom phrase is validated
/// against the downloaded model's tokens.txt before it is saved.
class WakeWordEditor extends StatefulWidget {
  const WakeWordEditor({
    super.key,
    required this.display,
    required this.tokens,
    required this.modelTokens,
    required this.onSave,
    required this.onError,
  });

  final String display;
  final String tokens;

  /// Null when the KWS model is absent; empty when it is present but unreadable.
  final Set<String>? modelTokens;
  final Future<void> Function(String display, String tokens) onSave;
  final void Function(String message) onError;

  @override
  State<WakeWordEditor> createState() => _WakeWordEditorState();
}

class _WakeWordEditorState extends State<WakeWordEditor> {
  late final _display = TextEditingController(text: widget.display);
  late final _tokens = TextEditingController(text: widget.tokens);

  @override
  void dispose() {
    _display.dispose();
    _tokens.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final display = _display.text.trim();
    final tokens = _tokens.text.trim();
    if (display.isEmpty || tokens.isEmpty) {
      widget.onError(context.l10n.wakeWordTokensInvalid);
      return;
    }
    final model = widget.modelTokens;
    if (model != null && !kwsTokensSupport(model, tokens)) {
      widget.onError(context.l10n.wakeWordTokensInvalid);
      return;
    }
    try {
      buildKwsKeywords(display: display, tokens: tokens);
    } on ArgumentError {
      widget.onError(context.l10n.wakeWordTokensInvalid);
      return;
    }
    await widget.onSave(display, tokens);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: OmiSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(context.l10n.wakeWordTitle, style: OmiType.subhead),
          const SizedBox(height: OmiSpacing.xs),
          Wrap(
            spacing: OmiSpacing.xs,
            children: [
              for (final entry in kWakeWordPresets.entries)
                OmiFilterChip(
                  key: ValueKey('wake_word_preset_${entry.key}'),
                  label: entry.key,
                  selected: _display.text.trim() == entry.key,
                  onSelected: () {
                    setState(() {
                      _display.text = entry.key;
                      _tokens.text = entry.value;
                    });
                  },
                ),
            ],
          ),
          const SizedBox(height: OmiSpacing.xs),
          TextField(
            key: const ValueKey('wake_word_display'),
            controller: _display,
            decoration: InputDecoration(labelText: context.l10n.wakeWordDisplayLabel),
          ),
          TextField(
            key: const ValueKey('wake_word_tokens'),
            controller: _tokens,
            autocorrect: false,
            decoration: InputDecoration(
              labelText: context.l10n.wakeWordTokensLabel,
              helperText: context.l10n.wakeWordTokensHint,
            ),
          ),
          const SizedBox(height: OmiSpacing.xs),
          OmiButton(
            key: const ValueKey('wake_word_save'),
            label: context.l10n.save,
            variant: OmiButtonVariant.secondary,
            expand: true,
            onPressed: _save,
          ),
        ],
      ),
    );
  }
}