import 'dart:convert';

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/env/local_fork.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

enum SensitiveInfoType {
  location('location'),
  voiceprint('voiceprint'),
  health('health'),
  contacts('contacts'),
  screenReading('screen_reading'),
  reminders('reminders');

  const SensitiveInfoType(this.storageKey);

  final String storageKey;
}

class SensitiveConsentRecord {
  const SensitiveConsentRecord({
    required this.version,
    required this.grantedAt,
    required this.scope,
  });

  final int version;
  final DateTime grantedAt;
  final String scope;

  Map<String, dynamic> toJson() => {
        'version': version,
        'grantedAt': grantedAt.toUtc().toIso8601String(),
        'scope': scope,
      };

  static SensitiveConsentRecord? fromJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      final version = decoded['version'];
      final grantedAt = decoded['grantedAt'];
      final scope = decoded['scope'];
      if (version is! int || grantedAt is! String || scope is! String) return null;
      final parsedTime = DateTime.tryParse(grantedAt);
      if (parsedTime == null) return null;
      return SensitiveConsentRecord(version: version, grantedAt: parsedTime.toUtc(), scope: scope);
    } catch (_) {
      return null;
    }
  }
}

String sensitiveConsentItemName(AppLocalizations l10n, SensitiveInfoType type) {
  return switch (type) {
    SensitiveInfoType.location => l10n.sensitiveConsentItemLocationTitle,
    SensitiveInfoType.voiceprint => l10n.sensitiveConsentItemVoiceprintTitle,
    SensitiveInfoType.health => l10n.sensitiveConsentItemHealthTitle,
    SensitiveInfoType.contacts => l10n.sensitiveConsentItemContactsTitle,
    SensitiveInfoType.screenReading => l10n.sensitiveConsentItemScreenReadingTitle,
    SensitiveInfoType.reminders => l10n.sensitiveConsentItemRemindersTitle,
  };
}

String sensitiveConsentItemBody(AppLocalizations l10n, SensitiveInfoType type) {
  return switch (type) {
    SensitiveInfoType.location => l10n.sensitiveConsentItemLocationBody,
    SensitiveInfoType.voiceprint => l10n.sensitiveConsentItemVoiceprintBody,
    SensitiveInfoType.health => l10n.sensitiveConsentItemHealthBody,
    SensitiveInfoType.contacts => l10n.sensitiveConsentItemContactsBody,
    SensitiveInfoType.screenReading => l10n.sensitiveConsentItemScreenReadingBody,
    SensitiveInfoType.reminders => l10n.sensitiveConsentItemRemindersBody,
  };
}

/// Whether this build can offer a new consent for [type].
///
/// The local-fork Android build has no Apple Health or Apple Reminders. An
/// existing consent still stays visible so it can be withdrawn, but it cannot
/// be granted again.
bool sensitiveConsentTypeAvailable(SensitiveInfoType type) {
  if (!localFork || defaultTargetPlatform != TargetPlatform.android) return true;
  return type != SensitiveInfoType.health && type != SensitiveInfoType.reminders;
}

class SensitiveConsentService {
  SensitiveConsentService._();

  static final SensitiveConsentService instance = SensitiveConsentService._();

  static const int currentVersion = 1;
  static const String _keyPrefix = 'sensitiveConsent.';
  static const String _scope = 'sensitive_personal_information_processing';

  String _keyFor(SensitiveInfoType type) => '$_keyPrefix${type.storageKey}';

  SensitiveConsentRecord? recordFor(SensitiveInfoType type) {
    final raw = SharedPreferencesUtil().getString(_keyFor(type));
    if (raw.isEmpty) return null;
    final record = SensitiveConsentRecord.fromJson(raw);
    if (record == null || record.version != currentVersion) return null;
    return record;
  }

  bool hasConsent(SensitiveInfoType type) => sensitiveConsentTypeAvailable(type) && recordFor(type) != null;

  Future<void> _grant(SensitiveInfoType type) async {
    final record = SensitiveConsentRecord(
      version: currentVersion,
      grantedAt: DateTime.now().toUtc(),
      scope: _scope,
    );
    await SharedPreferencesUtil().saveString(_keyFor(type), jsonEncode(record.toJson()));
  }

  Future<void> revoke(SensitiveInfoType type) async {
    await SharedPreferencesUtil().remove(_keyFor(type));
  }

  Future<bool> ensureConsent(BuildContext context, SensitiveInfoType type) async {
    if (!sensitiveConsentTypeAvailable(type)) return false;
    if (hasConsent(type)) return true;
    if (!context.mounted) return false;
    final granted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _SensitiveConsentDialog(type: type),
    );
    if (granted != true) return false;
    await _grant(type);
    return true;
  }
}

class _SensitiveConsentDialog extends StatefulWidget {
  const _SensitiveConsentDialog({required this.type});

  final SensitiveInfoType type;

  @override
  State<_SensitiveConsentDialog> createState() => _SensitiveConsentDialogState();
}

class _SensitiveConsentDialogState extends State<_SensitiveConsentDialog> {
  bool _accepted = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return OmiDialogCard(
      title: l10n.sensitiveConsentDialogTitle(sensitiveConsentItemName(l10n, widget.type)),
      message: sensitiveConsentItemBody(l10n, widget.type),
      content: OmiCheckboxRow(
        key: const Key('sensitive_consent_checkbox'),
        label: l10n.sensitiveConsentCheckbox,
        value: _accepted,
        onChanged: (value) => setState(() => _accepted = value),
      ),
      actions: [
        OmiDialogAction(
          key: const Key('sensitive_consent_decline'),
          label: l10n.sensitiveConsentDecline,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        OmiDialogAction(
          key: const Key('sensitive_consent_agree'),
          label: l10n.sensitiveConsentAgree,
          isDefault: true,
          onPressed: _accepted ? () => Navigator.of(context).pop(true) : null,
        ),
      ],
    );
  }
}
