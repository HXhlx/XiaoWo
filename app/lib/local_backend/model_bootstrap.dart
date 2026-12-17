import 'package:flutter/foundation.dart';

import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/local_backend/local_llm_models.dart' as llm;
import 'package:omi/local_backend/on_device_models.dart' as models;

/// Channels that must have their model on disk before the current routes can
/// run, minus the models already present. Voiceprint and wake models are added
/// when the first-run flow is about to record/arm them.
Set<String> requiredModelChannels({
  required ProviderSettings settings,
  required List<ProviderChannel> catalog,
  required Set<String> ready,
  required bool includeVoiceWake,
}) {
  final byId = {for (final c in catalog) c.id: c};
  final pending = <String>{};

  void addRouted(String id) {
    final channel = byId[id];
    if (channel != null && channel.requiresModel && !ready.contains(id)) pending.add(id);
  }

  // `embed` first: semantic search needs local-embed, and leaving it out of
  // this loop is why the provider-cards page could route local-embed but never
  // download it (B7 D-B7-3).
  for (final cap in const ['embed', 'asr', 'tts', 'llm', 'realtime']) {
    final chain = settings.routing[cap];
    if (chain == null) continue;
    addRouted(chain.primary);
    chain.fallbacks.forEach(addRouted);
  }

  if (includeVoiceWake) {
    for (final id in const ['local-diar', 'local-kws']) {
      final channel = byId[id];
      if (channel != null && channel.requiresModel && !ready.contains(id)) pending.add(id);
    }
  }
  return pending;
}

/// One background queue for every on-device model the app needs. Both the
/// onboarding provider step and Settings' save use it, so a model is never
/// downloaded from inside each option's row.
class ModelBootstrap {
  ModelBootstrap._();

  static final ModelBootstrap instance = ModelBootstrap._();

  /// The channel currently downloading, or null when the queue is idle.
  final ValueNotifier<String?> current = ValueNotifier<String?>(null);
  final ValueNotifier<double> fraction = ValueNotifier<double>(0);

  Future<void>? _running;

  /// [modelByChannel] names the model a card downloads where the card has
  /// a choice — today only the local LLM card, whose dropdown picks the
  /// engine and the size.
  Future<void> ensure(
    Iterable<String> channelIds, {
    Map<String, String> modelByChannel = const {},
  }) {
    final running = _running;
    if (running != null) return running;
    final ids = channelIds.where((id) => id.isNotEmpty).toSet();
    if (ids.isEmpty) return Future.value();
    _running = _run(ids, modelByChannel).whenComplete(() {
      _running = null;
      current.value = null;
      fraction.value = 0;
    });
    return _running!;
  }

  /// The model a card downloads. Only the local LLM card has a choice —
  /// the other cards' models are fixed by their catalog entry.
  static String? modelForChannel(
    String channelId,
    Map<String, String> modelByChannel,
  ) =>
      channelId == 'local-llm' ? llm.localLlmModelOrFallback(modelByChannel['local-llm']).id : null;

  Future<void> _run(Set<String> ids, Map<String, String> modelByChannel) async {
    const api = ProviderApi();
    for (final id in ids) {
      // The local LLM card downloads the model the user picked, not the
      // registry's first entry.
      final selected = ModelBootstrap.modelForChannel(id, modelByChannel);
      final downloaded =
          selected != null ? await llm.isLocalLlmModelDownloaded(selected) : await models.isOnDeviceModelDownloaded(id);
      if (downloaded) continue;
      current.value = id;
      fraction.value = 0;
      // The shared SenseVoice model gates the backend ASR chain: hold waiting
      // uploads until it lands (B3 D-B3-1), from this same decision point.
      final senseVoice = id == 'local-sensevoice';
      if (senseVoice) models.SenseVoiceDownload.inProgress = true;
      try {
        final bytes = selected != null
            ? await llm.downloadLocalLlmModel(
                selected,
                onProgress: (p) => fraction.value = p,
              )
            : await models.downloadOnDeviceModel(
                id,
                onProgress: (p) => fraction.value = p.fraction,
              );
        // The backend books the download per card, so the card id stays.
        await api.reportModelDownloaded(id, bytes);
      } finally {
        if (senseVoice) models.SenseVoiceDownload.inProgress = false;
      }
    }
  }
}
