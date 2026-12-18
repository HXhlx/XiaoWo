/// Offline chat eligibility for the local fork.
///
/// Sending with no network interface is allowed only when the build is the
/// local fork, the configured API base is a reachable loopback backend, the
/// resolved llm route is `local-llm`, and the model the backend will run is
/// downloaded.
library;

import 'dart:io';

import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/local_backend/local_llm_models.dart' as llm;

/// Whether an offline plain-text send may use the local chat model.
bool allowsOfflineChat({required bool localFork, required bool localModelReady}) => localFork && localModelReady;

/// Whether [baseUrl] names a loopback backend. A remote service can report
/// local provider settings, but an offline send would still go over the wire.
bool isLoopbackBackendUrl(String? baseUrl) {
  final uri = Uri.tryParse(baseUrl ?? '');
  if (uri == null || uri.host.isEmpty || (uri.scheme != 'http' && uri.scheme != 'https')) return false;
  final host = uri.host.toLowerCase();
  if (host == 'localhost') return true;
  return InternetAddress.tryParse(host)?.isLoopback ?? false;
}

/// The model the backend actually runs for `local-llm`: the saved pick, or the
/// registry default when none (or an unknown id) is stored, matching
/// `ProviderAccount.effectiveModel` and the provider-cards page.
String effectiveLocalLlmModelId(ProviderSettings settings) {
  final selected = settings.account('local-llm')?.selectedModels['llm'] ?? '';
  return llm.localLlmModelOrFallback(selected).id;
}

/// Resolves whether this build may send plain text with no network interface.
/// Any unreadable response, non-loopback base, non-local route, or undefined
/// model check fails closed.
Future<bool> resolveOfflineChatEligibility({
  required bool localFork,
  required String? apiBaseUrl,
  ProviderApi api = const ProviderApi(),
  Future<bool> Function(String modelId)? isModelDownloaded,
}) async {
  if (!localFork || !isLoopbackBackendUrl(apiBaseUrl)) return false;
  try {
    final settings = await api.getSettings();
    final active = await api.getActive();
    if (resolvedProviderRoute('llm', settings, active) != 'local-llm') return false;
    final modelId = effectiveLocalLlmModelId(settings);
    final probe = isModelDownloaded;
    if (probe != null) return await probe(modelId);
    return await llm.isLocalLlmModelDownloaded(modelId);
  } catch (_) {
    return false;
  }
}
