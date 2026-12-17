/// The prompt that tells the user a new build is ready.
///
/// The local fork cannot install anything by itself: the link opens in the browser and the user
/// installs the APK by hand. No install permission is asked for and nothing is installed
/// silently.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:omi/ui/feedback/omi_feedback.dart';
import 'package:omi/utils/l10n_extensions.dart';

import 'update_manifest.dart';

/// Opens the APK link in the browser.
///
/// Returns false when the browser could not be opened. Never throws.
Future<bool> openUpdateDownload(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// Shows "a new version is ready" without taking the screen away.
///
/// The toast sits at the bottom, disappears on its own, and does the one thing it promises:
/// its Download action opens [UpdateManifest.apkUrl] in the browser.
Future<void> showUpdateAvailablePrompt(
  BuildContext context,
  UpdateManifest manifest, {
  Future<bool> Function(Uri uri)? openUrl,
}) async {
  final uri = manifest.downloadUri;
  if (uri == null) return;

  final open = openUrl ?? openUpdateDownload;
  final l10n = context.l10n;
  OmiFeedback.infoWithAction(
    context,
    l10n.newVersionAvailable(manifest.version),
    actionLabel: l10n.download,
    onAction: () => unawaited(open(uri)),
  );
}
