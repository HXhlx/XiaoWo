import 'dart:async';

import 'package:flutter/material.dart';

import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/env/local_fork.dart' as env;
import 'package:omi/local_backend/embedded_backend.dart';
import 'package:omi/local_backend/model_bootstrap.dart';
import 'package:omi/local_backend/on_device_models.dart';
import 'package:omi/local_backend/on_device_surfaces.dart' show findWhisperModel;
import 'package:omi/pages/settings/provider_llm_picker.dart' show providerDownloadSize;
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';

/// The one explicit "download the speech model" entry for a device that can
/// record but has no usable ASR route.
///
/// The local fork downloads nothing by itself, and the live `/v4/listen` and
/// `/v2/sync-local-files` routes skip the system recognizer, so a fresh install
/// with no model and no cloud key would record words that never become text.
/// This shows only in the `localFork && kEmbeddedLocalBackend` build, only when
/// the saved ASR chain still names `local-sensevoice` and nothing on it is
/// usable, and it never writes or downloads until the reader taps.
///
/// One tap queues the single SenseVoice model through [ModelBootstrap]: bytes
/// already on disk skip the network and only re-register (the card then offers
/// a repair, not a download), a failure is retried from the same button, and a
/// result that lands after the page closed changes nothing here.
class SpeechModelOffer extends StatefulWidget {
  const SpeechModelOffer({super.key, this.enabled, this.bootstrap, this.apiClient, this.padding = EdgeInsets.zero});

  /// Test seam for the compile-time fork gate; production reads the defines.
  final bool? enabled;

  /// Tests pass their own queue and transport; the app uses the shared ones.
  final ModelBootstrap? bootstrap;
  final ProviderApi? apiClient;

  /// Applied only while the offer renders, so a caller can align it with a
  /// settings row without leaving an empty gap or divider when it is hidden.
  final EdgeInsetsGeometry padding;

  /// The on-device model this offer downloads.
  static const channel = 'local-sensevoice';

  @override
  State<SpeechModelOffer> createState() => _SpeechModelOfferState();
}

enum _Offer { none, download, repair }

class _SpeechModelOfferState extends State<SpeechModelOffer> {
  late final ModelBootstrap _bootstrap = widget.bootstrap ?? ModelBootstrap.instance;
  ProviderApi get _api => widget.apiClient ?? const ProviderApi();

  bool get _enabled => widget.enabled ?? (env.localFork && kEmbeddedLocalBackend);

  _Offer _offer = _Offer.none;
  bool _downloading = false;
  bool _failed = false;
  double _fraction = 0;

  bool? _whisperInstalled;

  @override
  void initState() {
    super.initState();
    if (_enabled) unawaited(_check());
  }

  Future<void> _check() async {
    final offer = await _resolveOffer();
    if (mounted) setState(() => _offer = offer);
  }

  /// Read-only: the probe never writes settings and never starts a download.
  /// A failed read hides the offer instead of guessing.
  Future<_Offer> _resolveOffer() async {
    if (SharedPreferencesUtil().useCustomStt) return _Offer.none;
    try {
      final settings = await _api.getSettings();
      final chain = settings.routing['asr'];
      if (chain == null) return _Offer.none;
      final ids = [if (chain.primary.isNotEmpty) chain.primary, ...chain.fallbacks];
      // Removed from the reader's own chain: that is an explicit choice.
      if (!ids.contains(SpeechModelOffer.channel)) return _Offer.none;
      final active = (await _api.getActive())['asr'] ?? const <String>[];
      for (final id in ids) {
        if (!active.contains(id) || id == 'local-asr-system') continue;
        switch (id) {
          // Both whisper cards read the same installed `ggml-*.bin`; the
          // legacy card is always active, so only the file decides.
          case 'local-stt' || 'local-whisper':
            if (await _whisperModelInstalled()) return _Offer.none;
          case SpeechModelOffer.channel:
            if (await _bootstrap.isReady(id)) return _Offer.none;
          default:
            // An activated cloud card has its key, so it transcribes these recordings.
            return _Offer.none;
        }
      }
      // Bytes already on disk only need their registration repaired.
      return await _bootstrap.isReady(SpeechModelOffer.channel) ? _Offer.repair : _Offer.download;
    } catch (_) {
      return _Offer.none;
    }
  }

  Future<bool> _whisperModelInstalled() async {
    final cached = _whisperInstalled;
    if (cached != null) return cached;
    var installed = false;
    try {
      installed = await findWhisperModel(await modelsRoot()) != null;
    } catch (_) {
      installed = false;
    }
    return _whisperInstalled = installed;
  }

  Future<void> _download() async {
    if (_downloading) return;
    setState(() {
      _downloading = true;
      _failed = false;
      _fraction = 0;
    });
    var ok = false;
    try {
      // The shared queue is one model per call; on-disk bytes skip the network.
      await _bootstrap.ensure(
        const [SpeechModelOffer.channel],
        apiClient: _api,
        onProgress: (p) {
          if (mounted) setState(() => _fraction = p);
        },
      );
      ok = true;
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
    if (!mounted) return;
    setState(() => _downloading = false);
    if (!ok) return;
    // The card is the outcome: once the route is usable it stops rendering.
    final offer = await _resolveOffer();
    if (mounted) setState(() => _offer = offer);
  }

  @override
  Widget build(BuildContext context) {
    if (!_enabled || _offer == _Offer.none) return const SizedBox.shrink();
    final l10n = context.l10n;
    final repair = _offer == _Offer.repair;
    final size = providerDownloadSize(kOnDeviceModelSizeBytes[SpeechModelOffer.channel]!);
    final label = _failed || repair ? l10n.tryAgain : '${l10n.onDeviceDownloadModel} · $size';
    final message = _failed
        ? l10n.providerModelDownloadFailed
        : repair
            ? l10n.providerModelDownloaded
            : l10n.providerSpeechModelHint;
    return Padding(
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(message, style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
          const SizedBox(height: OmiSpacing.sm),
          OmiButton(
            key: const Key('speech_model_offer_download'),
            label: label,
            size: OmiButtonSize.compact,
            expand: true,
            maxLines: null,
            isLoading: _downloading,
            onPressed: _downloading ? null : _download,
          ),
          if (_downloading) ...[
            const SizedBox(height: OmiSpacing.xs),
            Row(
              children: [
                Expanded(
                  child: ClipRRect(
                    borderRadius: OmiRadius.pillAll,
                    child: LinearProgressIndicator(
                      value: _fraction,
                      minHeight: 4,
                      backgroundColor: OmiColors.surface2,
                      color: OmiColors.accent,
                    ),
                  ),
                ),
                const SizedBox(width: OmiSpacing.sm),
                Text(
                  '${(_fraction * 100).round()}%',
                  style: OmiType.caption.copyWith(color: OmiColors.textSecondary),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
