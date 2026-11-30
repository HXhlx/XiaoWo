import 'package:flutter/material.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/pages/onboarding/local/owner_voiceprint_step.dart';
import 'package:omi/services/wake/wake_word_listener.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// Settings entry for the local build: shows whether a voiceprint exists,
/// re-records it, and deletes it. Re-recording disables the wake listener
/// until the new embedding is saved.
class OwnerVoiceprintPage extends StatefulWidget {
  const OwnerVoiceprintPage({super.key});

  @override
  State<OwnerVoiceprintPage> createState() => _OwnerVoiceprintPageState();
}

class _OwnerVoiceprintPageState extends State<OwnerVoiceprintPage> {
  OwnerVoiceprint? _profile;
  bool _redo = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final profile = await loadOwnerVoiceprint();
    if (mounted) setState(() => _profile = profile);
  }

  Future<void> _delete() async {
    await deleteOwnerVoiceprint();
    SharedPreferencesUtil().ownerVoiceprintRecorded = false;
    await WakeWordListener.instance.refresh();
    if (mounted) setState(() => _profile = null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (_redo) {
      return Scaffold(
        appBar: AppBar(leading: const OmiBackButton(), title: Text(l10n.voiceprintSettingsTitle)),
        body: OwnerVoiceprintStep(
          onDone: () async {
            await WakeWordListener.instance.refresh();
            if (mounted) setState(() => _redo = false);
            await _load();
          },
          onSkip: () async {
            await WakeWordListener.instance.refresh();
            if (mounted) setState(() => _redo = false);
          },
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(leading: const OmiBackButton(), title: Text(l10n.voiceprintSettingsTitle)),
      body: ListView(
        padding: const EdgeInsets.all(OmiSpacing.lg),
        children: [
          Text(
            _profile == null ? l10n.ownerVoiceprintNotRecorded : l10n.ownerVoiceprintSaved,
            style: OmiType.subhead,
          ),
          const SizedBox(height: OmiSpacing.lg),
          OmiButton(
            key: const ValueKey('voiceprint_settings_redo'),
            label: l10n.voiceprintSettingsRedo,
            expand: true,
            onPressed: () => setState(() => _redo = true),
          ),
          if (_profile != null) ...[
            const SizedBox(height: OmiSpacing.sm),
            OmiButton(
              key: const ValueKey('voiceprint_settings_delete'),
              label: l10n.voiceprintSettingsDelete,
              variant: OmiButtonVariant.secondary,
              expand: true,
              onPressed: _delete,
            ),
          ],
        ],
      ),
    );
  }
}
