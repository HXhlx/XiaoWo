import 'package:flutter/material.dart';

import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/local_backend/embedded_backend.dart';
import 'package:omi/providers/sync_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/error_message.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// The "Keep audio on phone" row's value: the day count this install follows. Never "Off":
/// audio that has not uploaded is always kept, whichever window is chosen.
String keepAudioOnPhoneValue(AppLocalizations l10n) =>
    l10n.localAudioKeepDays(SharedPreferencesUtil().localAudioRetentionDays);

/// Settings page: how many days original audio stays on this phone (owner decision 2026-12-08).
/// 7 days is the default, 1–30 days are the choices, and 30 is the longest. The same setting
/// drives the on-device backend's kept capture. Audio that has not uploaded yet is always kept,
/// whichever window is chosen; the 2 GB cap and the low-disk rule stay as before.
class LocalStoragePage extends StatefulWidget {
  const LocalStoragePage({super.key});

  static const dayChoices = [1, 3, 7, 14, 30];

  @override
  State<LocalStoragePage> createState() => _LocalStoragePageState();
}

class _LocalStoragePageState extends State<LocalStoragePage> {
  bool _isSaving = false;

  Future<void> _choose(int days) async {
    final l10n = context.l10n;
    final prefs = SharedPreferencesUtil();
    if (days == prefs.localAudioRetentionDays) return;
    // Shortening the window removes older audio from this phone at once: say so first.
    final confirmed = days >= prefs.localAudioRetentionDays ||
        await showOmiConfirm(
          context,
          title: l10n.localAudioKeepDaysConfirmTitle(days),
          message: l10n.localAudioKeepDaysConfirmMessage(days),
          confirmLabel: l10n.localAudioKeepRecentConfirmAction,
          destructive: true,
        );
    if (!confirmed || !mounted) return;

    setState(() => _isSaving = true);
    try {
      prefs.localAudioRetentionDays = days;
      final sync = context.read<SyncProvider>();
      sync.refreshWals();
      await sync.applySyncedCopyRetention();
      // The on-device backend keeps its own copy: push the new window at once.
      await EmbeddedLocalBackend.applyAudioRetentionDays(days);
      if (!mounted) return;
      setState(() => _isSaving = false);
      OmiFeedback.confirm(context, l10n.localStorageEnabled);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSaving = false);
      OmiFeedback.error(context, l10n.failedToUpdateSettings(readableError(e)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final prefs = SharedPreferencesUtil();
    final selected = prefs.localAudioRetentionDays;
    Widget? check(bool chosen) => chosen ? Icon(Icons.check, color: OmiColors.accent) : null;

    return Scaffold(
      appBar: AppBar(leading: const OmiBackButton(), title: Text(l10n.storeAudioOnPhone)),
      body: ListView(
        padding: const EdgeInsets.all(OmiSpacing.md),
        children: [
          OmiSettingsGroup(
            footer: l10n.storeAudioDescription,
            children: [
              for (final days in LocalStoragePage.dayChoices)
                OmiSettingsRow(
                  key: Key('keep_audio_$days'),
                  leading: FaIcon(days == 30 ? FontAwesomeIcons.infinity : FontAwesomeIcons.clockRotateLeft),
                  title: l10n.localAudioKeepDays(days),
                  subtitle: days == 7 ? l10n.localAudioKeepRecentSubtitle : null,
                  trailing: check(selected == days),
                  showChevron: false,
                  onTap: _isSaving ? null : () => _choose(days),
                ),
            ],
          ),
        ],
      ),
    );
  }
}
