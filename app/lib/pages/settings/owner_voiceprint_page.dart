import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/device_voiceprint_source.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/owner_voiceprint_controller.dart';
import 'package:omi/pages/onboarding/local/owner_voiceprint_step.dart';
import 'package:omi/providers/capture_provider.dart';
import 'package:omi/services/services.dart';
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
  DeviceVoiceprintSource? _deviceSource;

  @override
  void dispose() {
    _deviceSource?.stop();
    super.dispose();
  }

  /// The voiceprint is recorded through the 小蜗: the same microphone the wake
  /// word is heard on. A print from another microphone cannot be compared with
  /// a wake window, so the phone's microphone is only a fallback.
  OwnerVoiceprintController _controller() {
    DeviceVoiceprintSource? source;
    try {
      final capture = context.read<CaptureProvider>();
      source = _deviceSource ??= DeviceVoiceprintSource(
        addListener: capture.addDeviceAudioListener,
        removeListener: capture.removeDeviceAudioListener,
        codec: () => capture.pendantTapCodec,
      );
    } catch (_) {
      source = null;
    }
    if (source != null) {
      return OwnerVoiceprintController(startMic: source.start, stopMic: source.stop);
    }
    return OwnerVoiceprintController(
      startMic: (onPcm) => ServiceManager.instance().mic.start(onByteReceived: onPcm),
      stopMic: () => ServiceManager.instance().mic.stop(),
    );
  }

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
    if (mounted) setState(() => _profile = null);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    if (_redo) {
      return Scaffold(
        appBar: AppBar(leading: const OmiBackButton(), title: Text(l10n.voiceprintSettingsTitle)),
        body: OwnerVoiceprintStep(
          askConsent: true,
          controller: _controller(),
          onDone: () async {
            if (mounted) setState(() => _redo = false);
            await _load();
          },
          onSkip: () async {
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
          if (_profile == null && SharedPreferencesUtil().kwsEnabled) ...[
            const SizedBox(height: OmiSpacing.sm),
            Text(
              l10n.voiceprintSettingsWakeMissing,
              key: const ValueKey('voiceprint_settings_wake_missing'),
              style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
            ),
          ],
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
          const SizedBox(height: OmiSpacing.lg),
          // The wake gate's refusals: a local counter, no audio and no
          // identity behind it.
          Text(
            l10n.wakeGateRejectedCount(SharedPreferencesUtil().wakeGateRejectedCount),
            key: const ValueKey('voiceprint_settings_rejected_count'),
            style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
          ),
        ],
      ),
    );
  }
}
