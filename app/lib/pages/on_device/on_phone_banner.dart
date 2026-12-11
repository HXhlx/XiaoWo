import 'package:flutter/material.dart';

import 'package:omi/pages/on_device/on_device_components.dart';
import 'package:omi/providers/usage_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// Shown while a free plan's capture transcribes on this phone: this fork has no purchase surface,
/// so the upsell banner never shows.
bool showOnPhoneBanner({required bool transcribingOnPhone, required UsageProvider usage}) => false;

class OnPhoneTranscriptionBanner extends StatelessWidget {
  const OnPhoneTranscriptionBanner({super.key, this.onUpgrade});

  /// Kept for out-of-set test callers; there is no plans opener in this fork.
  final VoidCallback? onUpgrade;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.fromLTRB(OmiSpacing.md, OmiSpacing.xs, OmiSpacing.md, 0),
      child: Semantics(
        button: true,
        label: '${l10n.transcribingOnThisPhone}. ${l10n.getPro}',
        excludeSemantics: true,
        child: Material(
          color: OmiColors.surface1,
          borderRadius: BorderRadius.circular(OmiRadius.pill),
          child: InkWell(
            key: const Key('on_phone_banner'),
            borderRadius: BorderRadius.circular(OmiRadius.pill),
            onTap: onUpgrade,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: OmiSpacing.md),
                child: Row(
                  children: [
                    Icon(onDevicePhoneIcon, size: 18, color: OmiColors.textSecondary),
                    const SizedBox(width: OmiSpacing.sm),
                    Expanded(child: Text(l10n.transcribingOnThisPhone, style: OmiType.subhead)),
                    Text(l10n.getPro, style: OmiType.subhead.copyWith(fontWeight: FontWeight.w600)),
                    Icon(Icons.chevron_right, size: 18, color: OmiColors.textSecondary),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
