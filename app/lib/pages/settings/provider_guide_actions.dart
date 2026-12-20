import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart' show CancelToken;

import 'package:omi/backend/http/api/provider_settings.dart' as api;
import 'package:omi/local_backend/local_llm_models.dart' as llm;
import 'package:omi/local_backend/model_bootstrap.dart';

/// Thrown by the enable helpers when the caller left before the write should
/// land. Pages treat it as "do nothing", never as success.
class ProviderEnableCancelled implements Exception {
  const ProviderEnableCancelled();
}

/// Makes [channelId] the primary of the chain for `llm` while keeping the old
/// primary and fallbacks, minus the new primary and duplicates (D-B3-5).
api.RouteChain promoteRoute(api.RouteChain? existing, String channelId) {
  final fallbacks = <String>[];
  void add(String id) {
    if (id.isNotEmpty && id != channelId && !fallbacks.contains(id)) {
      fallbacks.add(id);
    }
  }

  if (existing != null) {
    add(existing.primary);
    existing.fallbacks.forEach(add);
  }
  return api.RouteChain(primary: channelId, fallbacks: fallbacks);
}

/// Returns [settings] with [channelId] chosen for `llm`, every other account
/// field and route untouched. [selectedModel] null keeps the current model
/// choice; a non-empty value pins it; empty restores the catalog default.
api.ProviderSettings withLlmRouteAndModel(
  api.ProviderSettings settings, {
  required String channelId,
  String? selectedModel,
  String defaultVoice = '',
}) {
  final existing = settings.account(channelId);
  var account = existing ?? api.ProviderAccount(id: channelId, defaultVoice: defaultVoice);
  if (selectedModel != null) {
    final models = Map<String, String>.of(account.selectedModels);
    if (selectedModel.isEmpty) {
      models.remove('llm');
    } else {
      models['llm'] = selectedModel;
    }
    account = account.copyWith(selectedModels: models);
  }

  final accounts = <api.ProviderAccount>[];
  var replaced = false;
  for (final a in settings.accounts) {
    if (a.id == channelId) {
      accounts.add(account);
      replaced = true;
    } else {
      accounts.add(a);
    }
  }
  if (!replaced) accounts.add(account);

  final routing = Map<String, api.RouteChain>.of(settings.routing);
  routing['llm'] = promoteRoute(settings.routing['llm'], channelId);
  return api.ProviderSettings(
    version: settings.version,
    accounts: accounts,
    routing: routing,
  );
}

/// One write that switches `llm` to [channelId] and pins the chosen model.
Future<api.ProviderSettings> applyLlmEnable({
  required api.ProviderApi client,
  required api.ProviderSettings settings,
  required String channelId,
  String? selectedModel,
  String defaultVoice = '',
  bool Function()? isActive,
}) async {
  if (isActive != null && !isActive()) throw const ProviderEnableCancelled();
  final next = withLlmRouteAndModel(
    settings,
    channelId: channelId,
    selectedModel: selectedModel,
    defaultVoice: defaultVoice,
  );
  return client.saveSettings(next);
}

/// Downloads [modelId] (or reuses it when already on disk), lets the bootstrap
/// register the finished download, then writes the one settings document that
/// pins the model and makes `local-llm` the primary. A failed download throws
/// before any settings write, so the current route is never switched.
Future<api.ProviderSettings> enableLocalLlm({
  required api.ProviderApi client,
  required api.ProviderSettings settings,
  required List<api.ProviderChannel> catalog,
  required String modelId,
  required ModelBootstrap bootstrap,
  bool allowDownloads = true,
  ValueChanged<double>? onProgress,
  bool Function()? isActive,
  api.ProviderSettings Function()? settingsProvider,
  CancelToken? cancelToken,
}) async {
  if (llm.localLlmModel(modelId) == null) {
    throw ArgumentError.value(modelId, 'modelId', 'unknown on-device llm model');
  }
  if (isActive != null && !isActive()) throw const ProviderEnableCancelled();
  if (!allowDownloads && !await bootstrap.isReady('local-llm', model: modelId)) {
    throw StateError('on-device model downloads are disabled');
  }
  await bootstrap.ensure(
    const ['local-llm'],
    modelByChannel: {'local-llm': modelId},
    apiClient: client,
    onProgress: onProgress,
    cancelToken: cancelToken,
  );
  if (cancelToken?.isCancelled ?? false) throw const ProviderEnableCancelled();
  if (isActive != null && !isActive()) throw const ProviderEnableCancelled();
  final channel =
      catalog.where((c) => c.id == 'local-llm').isEmpty ? null : catalog.firstWhere((c) => c.id == 'local-llm');
  return applyLlmEnable(
    client: client,
    settings: settingsProvider?.call() ?? settings,
    channelId: 'local-llm',
    selectedModel: modelId,
    defaultVoice: channel?.defaultVoice ?? '',
    isActive: isActive,
  );
}

/// Enables a cloud provider for `llm`. A non-empty [key] goes only through
/// [api.ProviderApi.setKey] and must return activated; an empty [key] reuses a
/// provider already activated for `llm` in [activeLlmIds]. Settings are
/// written once and never contain the key.
Future<api.ProviderSettings> enableCloudLlm({
  required api.ProviderApi client,
  required api.ProviderSettings settings,
  required List<api.ProviderChannel> catalog,
  required List<String> activeLlmIds,
  required String providerId,
  required String key,
  required String modelId,
  bool Function()? isActive,
}) async {
  if (providerId.isEmpty) {
    throw ArgumentError.value(providerId, 'providerId');
  }
  if (providerId.startsWith('local-')) {
    throw StateError('a local provider cannot be enabled as cloud: $providerId');
  }
  api.ProviderChannel? channel;
  for (final c in catalog) {
    if (c.id == providerId) {
      channel = c;
      break;
    }
  }
  final existing = settings.account(providerId);
  final supportsLlm = channel != null
      ? channel.capabilities.contains('llm')
      : existing != null && existing.capabilities.contains('llm');
  if (!supportsLlm) {
    // Never probe or store a key for an unknown, local or non-LLM endpoint.
    throw StateError('provider does not support llm: $providerId');
  }
  if (isActive != null && !isActive()) throw const ProviderEnableCancelled();

  final trimmed = key.trim();
  if (trimmed.isNotEmpty) {
    final activated = await client.setKey(providerId, trimmed);
    if (!activated) {
      throw StateError('provider key was not activated');
    }
  } else if (!activeLlmIds.contains(providerId)) {
    throw StateError('provider is not activated: $providerId');
  }
  if (isActive != null && !isActive()) throw const ProviderEnableCancelled();
  return applyLlmEnable(
    client: client,
    settings: settings,
    channelId: providerId,
    // Empty means the provider's default model: clear any pinned id instead
    // of silently keeping the old one.
    selectedModel: modelId,
    defaultVoice: channel?.defaultVoice ?? existing?.defaultVoice ?? '',
    isActive: isActive,
  );
}
