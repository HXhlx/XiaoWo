import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart' show CancelToken;

import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/local_backend/local_llm_models.dart' as llm;
import 'package:omi/local_backend/on_device_models.dart' as models;

/// Reads whether [channelId]'s model is on disk right now. [model] is the
/// resolved registry id for `local-llm`, null for the fixed-model channels.
typedef ModelReadyProbe = Future<bool> Function(String channelId, String? model);

/// Downloads the model and returns its size in bytes. Same [model] contract as
/// [ModelReadyProbe].
typedef ModelDownload = Future<int> Function(String channelId, String? model, ValueChanged<double> onProgress);

/// One background queue for the on-device models a caller explicitly asks for:
/// the model a card's download action names, or the one the owner/wake screens
/// need. Nothing is fetched implicitly — the caller owns the list.
///
/// Tests build their own instance with [ready] and [download] fakes; the app
/// uses [instance], which probes and downloads the real device files.
class ModelBootstrap {
  ModelBootstrap({ModelReadyProbe? ready, ModelDownload? download})
      : _ready = ready ?? _localReady,
        _download = download;

  static final ModelBootstrap instance = ModelBootstrap();

  /// The only card whose downloaded model the user picks.
  static const String localLlmChannel = 'local-llm';

  /// The channel currently downloading, or null when the queue is idle.
  final ValueNotifier<String?> current = ValueNotifier<String?>(null);
  final ValueNotifier<double> fraction = ValueNotifier<double>(0);

  final ModelReadyProbe _ready;
  final ModelDownload? _download;

  /// Jobs waiting or running, keyed by their (id, model) set, so a repeated
  /// request joins the running one instead of starting a second download.
  /// A request with a [CancelToken] gets its own key: cancelling one page's
  /// round must never touch another caller's job.
  final Map<(String, CancelToken?), Future<void>> _inFlight = {};

  /// Progress listeners per job key: a caller that joins a running job still
  /// gets every tick instead of sitting at 0.
  final Map<(String, CancelToken?), List<ValueChanged<double>>> _sinks = {};

  /// The job whose download is running, if any. Only it owns [fraction].
  (String, CancelToken?)? _activeKey;

  /// Never completes with an error, so the next job always starts even when
  /// the one before it failed.
  Future<void> _tail = Future<void>.value();

  /// [modelByChannel] names the model a card downloads where the card has
  /// a choice — today only the local LLM card, whose dropdown picks the
  /// engine and the size. [onProgress] receives 0..1 for the download that is
  /// running; [current]/[fraction] keep serving the owner/wake screens.
  /// [cancelToken] stops this round: a cancelled job reports no activation
  /// and a late download completion is not treated as success.
  ///
  /// Requests never run at once: a different request queues behind the
  /// running one, so one caller's result is never reported as another's.
  Future<void> ensure(
    Iterable<String> channelIds, {
    Map<String, String> modelByChannel = const {},
    ProviderApi? apiClient,
    ValueChanged<double>? onProgress,
    CancelToken? cancelToken,
  }) {
    final targets = <String, String?>{
      for (final id in channelIds)
        if (id.isNotEmpty) id: modelForChannel(id, modelByChannel),
    };
    if (targets.isEmpty) return Future<void>.value();
    if (cancelToken?.isCancelled ?? false) {
      return Future<void>.error(llm.LocalLlmDownloadCancelled(targets.keys.first));
    }
    final baseKey = (targets.entries.map((e) => '${e.key}=${e.value ?? ''}').toList()..sort()).join('&');
    // A record compares structurally: same request + same token joins, while
    // another token (or none) is a separate job and cannot cancel or pollute it.
    final key = (baseKey, cancelToken);

    final running = _inFlight[key];
    if (running != null) {
      if (onProgress != null) {
        _sinks.putIfAbsent(key, () => <ValueChanged<double>>[]).add(onProgress);
        // Only the running job owns `fraction`; a queued joiner must not be
        // handed another job's progress.
        if (_activeKey == key) onProgress(fraction.value);
      }
      return running;
    }

    if (onProgress != null) _sinks[key] = <ValueChanged<double>>[onProgress];
    final api = apiClient ?? const ProviderApi();
    final job = _tail.then((_) => _run(targets, api, key, cancelToken)).whenComplete(() {
      _inFlight.remove(key);
      _sinks.remove(key);
      if (_activeKey == key) {
        _activeKey = null;
        current.value = null;
        fraction.value = 0;
      }
    });
    _tail = job.catchError((_) {});
    _inFlight[key] = job;
    return job;
  }

  /// Whether [id]'s model exists on this device. [model] is the exact model
  /// the card would use; `local-llm` resolves it through the registry, so a
  /// picked Cactus model is probed as itself, never as the default.
  Future<bool> isReady(String id, {String? model}) =>
      _ready(id, id == localLlmChannel ? llm.localLlmModelOrFallback(model).id : null);

  /// The model a card downloads. Only the local LLM card has a choice —
  /// the other cards' models are fixed by their catalog entry.
  static String? modelForChannel(
    String channelId,
    Map<String, String> modelByChannel,
  ) =>
      channelId == localLlmChannel ? llm.localLlmModelOrFallback(modelByChannel[localLlmChannel]).id : null;

  Future<void> _run(
    Map<String, String?> targets,
    ProviderApi api,
    (String, CancelToken?) key,
    CancelToken? cancelToken,
  ) async {
    _throwIfCancelled(targets.keys.first, cancelToken);
    _activeKey = key;
    for (final target in targets.entries) {
      final id = target.key;
      final selected = target.value;
      _throwIfCancelled(id, cancelToken);
      var bytes = 0;
      if (!await _ready(id, selected)) {
        _throwIfCancelled(id, cancelToken);
        current.value = id;
        fraction.value = 0;
        // The shared SenseVoice model gates the backend ASR chain: hold
        // waiting uploads until it lands (B3 D-B3-1), from this same
        // decision point.
        final senseVoice = id == 'local-sensevoice';
        if (senseVoice) models.SenseVoiceDownload.inProgress = true;
        try {
          bytes = await _downloadModel(id, selected, cancelToken, (p) {
            // The SDK's own 1 can arrive before checksum/extraction finishes
            // (it fires once the byte count is known), so local-llm's 1 is
            // only delivered below, after the weights are verified.
            if (id == localLlmChannel && p >= 1) return;
            if (!(cancelToken?.isCancelled ?? false)) _tick(key, p);
          });
        } finally {
          if (senseVoice) models.SenseVoiceDownload.inProgress = false;
        }
        // A cancelled round never registers, even when the controlled fake or
        // a synchronous native step finished after the cancel.
        _throwIfCancelled(id, cancelToken);
        if (!await _ready(id, selected)) {
          throw StateError('model for $id is not downloaded after its download finished');
        }
      }
      _throwIfCancelled(id, cancelToken);
      // The local LLM host may only drop its cancel invitation once the
      // weights are verified complete: exactly one 1 here, just before the
      // report, and only for local-llm (other channels keep their own ticks).
      if (id == localLlmChannel) _tick(key, 1);
      // A cancel that raced the callback (or landed after the download's own
      // 1) still stops the registration below.
      _throwIfCancelled(id, cancelToken);
      // Files on disk skip the network but still register: a card whose
      // backend row was lost (or names the wrong model) is repaired here.
      // Once this PUT left, the registration stands: a later cancel must not
      // remove it, only the on-disk model metadata is kept.
      final activated = await api.reportModelDownloaded(
        id,
        bytes > 0 ? bytes : _knownSize(id, selected),
        model: selected,
      );
      if (!activated) throw StateError('channel $id was not activated by its model report');
    }
  }

  Future<int> _downloadModel(
    String id,
    String? selected,
    CancelToken? cancelToken,
    ValueChanged<double> onProgress,
  ) {
    final injected = _download;
    if (injected != null) return injected(id, selected, onProgress);
    if (id == localLlmChannel) {
      return llm.downloadLocalLlmModel(
        selected ?? llm.localLlmModelOrFallback(null).id,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    }
    return models.downloadOnDeviceModel(id, onProgress: (p) => onProgress(p.fraction));
  }

  void _tick((String, CancelToken?) key, double value) {
    fraction.value = value;
    for (final sink in List<ValueChanged<double>>.of(_sinks[key] ?? const <ValueChanged<double>>[])) {
      sink(value);
    }
  }

  static void _throwIfCancelled(String id, CancelToken? token) {
    if (token != null && token.isCancelled) throw llm.LocalLlmDownloadCancelled(id);
  }

  static int _knownSize(String id, String? model) =>
      id == localLlmChannel ? llm.localLlmModelOrFallback(model).sizeBytes : (models.kOnDeviceModelSizeBytes[id] ?? 0);

  static Future<bool> _localReady(String id, String? model) async {
    if (id == localLlmChannel) {
      return llm.isLocalLlmModelDownloaded(model ?? llm.localLlmModelOrFallback(null).id);
    }
    return models.isOnDeviceModelDownloaded(id);
  }
}
