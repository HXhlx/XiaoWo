import 'package:flutter/material.dart';

import 'package:omi/services/compliance/sensitive_consent_service.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

class SensitiveConsentPage extends StatefulWidget {
  const SensitiveConsentPage({super.key});

  @override
  State<SensitiveConsentPage> createState() => _SensitiveConsentPageState();
}

class _SensitiveConsentPageState extends State<SensitiveConsentPage> {
  void _refresh() {
    if (mounted) setState(() {});
  }

  String _formatTime(DateTime time) {
    final local = time.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  }

  Future<void> _toggle(SensitiveInfoType type) async {
    final service = SensitiveConsentService.instance;
    final record = service.recordFor(type);
    if (record == null) {
      if (!sensitiveConsentTypeAvailable(type)) return;
      final granted = await service.ensureConsent(context, type);
      if (!mounted) return;
      if (!granted) {
        OmiFeedback.info(context, context.l10n.sensitiveConsentRequiredMessage);
        return;
      }
      _refresh();
      return;
    }

    final l10n = context.l10n;
    final name = sensitiveConsentItemName(l10n, type);
    final confirmed = await showOmiConfirm(
      context,
      title: l10n.sensitiveConsentWithdrawTitle,
      message: l10n.sensitiveConsentWithdrawMessage(name),
      confirmLabel: l10n.sensitiveConsentWithdraw,
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await service.revoke(type);
    if (!mounted) return;
    OmiFeedback.confirm(context, l10n.sensitiveConsentWithdrawn);
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final service = SensitiveConsentService.instance;
    final types = [
      for (final type in SensitiveInfoType.values)
        if (sensitiveConsentTypeAvailable(type) || service.recordFor(type) != null) type,
    ];
    return Scaffold(
      appBar: AppBar(leading: const OmiBackButton(), title: Text(l10n.sensitiveConsentPageTitle)),
      body: ListView(
        padding: const EdgeInsets.all(OmiSpacing.md),
        children: [
          Text(
            l10n.sensitiveConsentPageIntro,
            style: OmiType.subhead.copyWith(color: OmiColors.textSecondary, height: 1.45),
          ),
          const SizedBox(height: OmiSpacing.lg),
          OmiSettingsGroup(
            children: [
              for (final type in types)
                Builder(
                  builder: (context) {
                    final record = service.recordFor(type);
                    final String subtitle;
                    final String action;
                    if (record != null) {
                      subtitle = l10n.sensitiveConsentGrantedAt(_formatTime(record.grantedAt));
                      action = l10n.sensitiveConsentWithdraw;
                    } else {
                      subtitle = l10n.sensitiveConsentNotGranted;
                      action = l10n.sensitiveConsentGrant;
                    }
                    return OmiSettingsRow(
                      key: ValueKey('sensitive_consent_${type.storageKey}'),
                      leading: Icon(_iconFor(type)),
                      title: sensitiveConsentItemName(l10n, type),
                      subtitle: subtitle,
                      trailing: Text(
                        action,
                        style: OmiType.subhead.copyWith(color: OmiColors.textPrimary),
                      ),
                      onTap: () => _toggle(type),
                    );
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  IconData _iconFor(SensitiveInfoType type) {
    return switch (type) {
      SensitiveInfoType.location => Icons.location_on_outlined,
      SensitiveInfoType.voiceprint => Icons.graphic_eq_rounded,
      SensitiveInfoType.health => Icons.favorite_border_rounded,
      SensitiveInfoType.contacts => Icons.contacts_outlined,
      SensitiveInfoType.screenReading => Icons.screen_search_desktop_outlined,
      SensitiveInfoType.reminders => Icons.checklist_rounded,
    };
  }
}
