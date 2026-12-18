import 'dart:async';

import 'package:flutter/material.dart';

import 'package:omi/backend/http/api/provider_settings.dart' as api;
import 'package:omi/backend/preferences.dart';
import 'package:omi/local_backend/local_llm_models.dart' as llm;
import 'package:omi/local_backend/model_bootstrap.dart';
import 'package:omi/local_backend/owner_voiceprint.dart';
import 'package:omi/local_backend/on_device_models.dart' as models;
import 'package:omi/local_backend/sherpa_kws_surface.dart';
import 'package:omi/local_backend/wake_kws_listener.dart';
import 'package:omi/pages/settings/owner_voiceprint_page.dart';
import 'package:omi/pages/settings/transcription/transcription_fields.dart';
import 'package:omi/pages/settings/wake_word_editor.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/l10n_extensions.dart';
import 'package:omi/utils/other/temp.dart';

/// Provider cards: one expandable local card grouping every on-device model
/// and utility, and one expandable card per cloud supplier listing every
/// service it offers, each with a dropdown whose default is the newest model.
/// Below the cards, a unified channel section picks the primary provider per
/// service and only lists activated providers.
///
/// All state lives on the local backend (`/v1/provider/*`), which routes every
/// LLM/STT/TTS call through the selected card.
///
/// The view is embeddable: the settings page wraps it with a [Scaffold], and
/// the local first-run flow renders it as an onboarding step.
class ProviderCardsView extends StatefulWidget {
  const ProviderCardsView({
    super.key,
    this.apiClient,
    this.embedded = false,
    this.autoDownloadModels = true,
    this.onContinue,
    this.onSkip,
  });

  /// Test seam.
  final api.ProviderApi? apiClient;

  /// Embedded in onboarding: tighter padding, onboarding footer actions.
  final bool embedded;

  /// Settings saves queue the selected models; tests disable the network queue.
  final bool autoDownloadModels;

  /// Onboarding: continue after saving and queueing the models.
  final VoidCallback? onContinue;

  /// Onboarding: skip without saving (models still queue for the next pages).
  final VoidCallback? onSkip;

  @override
  State<ProviderCardsView> createState() => _ProviderCardsViewState();
}

class ProviderCardsPage extends StatelessWidget {
  const ProviderCardsPage({super.key, this.apiClient, this.autoDownloadModels = true});

  /// Test seam.
  final api.ProviderApi? apiClient;
  final bool autoDownloadModels;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: const ValueKey('settings_page_provider_cards'),
      appBar: AppBar(
        leading: const OmiBackButton(),
        title: Text(context.l10n.providerCards),
      ),
      body: ProviderCardsView(apiClient: apiClient, autoDownloadModels: autoDownloadModels),
    );
  }
}

/// Services shown as rows inside a card, in display order.
const List<String> _cardCapabilities = ['asr', 'tts', 'llm', 'realtime', 'vision', 'video', 'embed'];

/// Services the unified channel section routes. Vision follows the LLM and
/// video is not routed by this page, so neither is offered here. Embedding is
/// internal to memory search — no user-facing route chain.
const List<String> _routedCapabilities = ['asr', 'tts', 'llm', 'realtime'];

/// Expansion key of the single local card (not a channel id).
const String _localCardKey = '__local__';

/// Local service rows inside the combined card, in display order.
const List<String> _localCardCapabilities = ['asr', 'tts', 'llm', 'embed'];

/// On-device downloads that serve no routable service.
const List<String> _localUtilityIds = ['local-diar', 'local-denoise', 'local-kws', 'local-punct'];

class _ProviderCardsViewState extends State<ProviderCardsView> {
  late final api.ProviderApi _api = widget.apiClient ?? const api.ProviderApi();

  bool _loading = true;
  String? _error;
  List<api.ProviderChannel> _catalog = const [];
  Map<String, List<String>> _active = const {};

  /// Draft settings being edited. Saved on demand.
  api.ProviderSettings? _draft;

  /// Per-card key input controllers, created lazily.
  final Map<String, TextEditingController> _keyControllers = {};

  /// Cards whose services are expanded.
  final Set<String> _expanded = {};

  /// `requiresModel` cards the user reported downloaded to the backend
  /// (mirror of `provider_model:<id>` rows).
  final Set<String> _modelReady = {};

  /// Backend card switches (`/v1/provider/flags`); the `local-denoise`
  /// switch reads `audio_denoise` from here. Empty when the backend is older.
  Map<String, bool> _flags = const {};

  /// The `local-kws` switch lives in app preferences, not on the backend:
  /// the wake listener consumes the spotter in the app process.
  bool _kwsEnabled = false;

  /// Tokens the downloaded KWS model can match, for the wake-word editor.
  Set<String>? _kwsModelTokens;

  /// Whether an owner voiceprint exists. The wake word may only be turned on
  /// with one: without it every wake would be refused.
  bool _voiceprintReady = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _keyControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  api.ProviderChannel? _channelOf(String id) {
    for (final c in _catalog) {
      if (c.id == id) return c;
    }
    return null;
  }

  bool _isLocal(String id) => id.startsWith('local-');

  /// Refreshes the activated lists without reloading the settings draft, so a
  /// model download does not discard an unsaved local engine choice.
  Future<void> _refreshActive() async {
    try {
      final active = await _api.getActive();
      if (mounted) setState(() => _active = active);
    } catch (_) {
      // Secondary to the cards; keep the last known activation lists.
    }
  }

  /// Reloads catalog, settings and activation. [keepDraft] leaves the
  /// on-screen selections alone: a refresh after a model download must not
  /// discard dropdown choices the user has not saved yet — only the
  /// downloaded-state and activation lists are worth refreshing then.
  Future<void> _load({bool keepDraft = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final catalog = await _api.getCatalog();
      final settings = await _api.getSettings();
      final active = await _api.getActive();
      // The switches are secondary to the cards: an older backend without
      // the flags route must not fail the whole page.
      Map<String, bool> flags;
      try {
        flags = await _api.getFlags();
      } on api.ProviderApiException {
        flags = const {};
      }
      final kwsEnabled = SharedPreferencesUtil().kwsEnabled;
      final kwsTokens = await kwsModelTokens();
      // The voiceprint lives in a file: a build without one cannot turn the
      // wake word on, and the switch says so.
      var voiceprintReady = false;
      try {
        voiceprintReady = await loadOwnerVoiceprint() != null;
      } catch (_) {
        voiceprintReady = false;
      }
      if (!mounted) return;
      // The retired 0.6B GGUF is dead weight now that the card runs
      // Qwen3.5 models; drop it on the first load.
      await llm.purgeLegacyLocalLlmModel();
      // On-device model cards: already-downloaded check is local (files on
      // disk), so the page reflects reality even before the backend row.
      // The local LLM card follows the model the user picked: the old
      // model's download must not make the new one look ready.
      final selectedLlm = _localLlmModelId(keepDraft ? (_draft ?? settings) : settings);
      final ready = <String>{};
      for (final c in catalog.where((c) => c.requiresModel)) {
        if (c.id == 'local-llm') {
          if (await llm.isLocalLlmModelDownloaded(selectedLlm)) ready.add(c.id);
        } else if (await models.isOnDeviceModelDownloaded(c.id)) {
          ready.add(c.id);
        }
      }
      if (!mounted) return;
      setState(() {
        _catalog = catalog;
        _draft = keepDraft ? (_draft ?? settings) : settings;
        _active = active;
        _flags = flags;
        _kwsEnabled = kwsEnabled;
        _kwsModelTokens = kwsTokens;
        _voiceprintReady = voiceprintReady;
        _modelReady
          ..clear()
          ..addAll(ready);
        _loading = false;
      });
      // Files already on disk mean the local card is downloaded even if the
      // backend row was lost; report it once so routing sees it as activated.
      for (final id in ready) {
        if (!active.values.any((ids) => ids.contains(id))) {
          unawaited(
            _api.reportModelDownloaded(id, _modelSizeBytes(id)).then((_) => _refreshActive()).catchError((_) {}),
          );
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _discoverCard(String id) async {
    final channel = _channelOf(id);
    var draft = _draft;
    if (channel == null || draft == null) return;
    var account = draft.account(id);
    if (account == null) return;
    var changed = false;
    for (final cap in channel.capabilities) {
      try {
        final models = await _api.discover(id, cap);
        if (models.isEmpty) continue;
        account = account!.copyWith(
          discoveredModels: {...account.discoveredModels, cap: models},
        );
        draft = _withAccount(draft!, account);
        changed = true;
      } catch (_) {
        // Discovery is best-effort; static/free entries stay usable.
      }
    }
    if (changed && mounted) setState(() => _draft = draft);
  }

  /// Candidate models for a card row: discovered then static, newest first.
  /// The backend applies the same ordering, so the first entry is the default.
  List<String> _candidates(api.ProviderAccount account, String cap) {
    final channel = _channelOf(account.id);
    final discovered = account.discoveredModels[cap] ?? const <String>[];
    final staticList = channel?.staticModels[cap] ?? const <String>[];
    final merged = <String>[...discovered];
    for (final m in staticList) {
      if (!merged.contains(m)) merged.add(m);
    }
    final manual = account.selectedModels[cap];
    if (manual != null && manual.isNotEmpty && !merged.contains(manual)) {
      merged.insert(0, manual);
    }
    // Free ids first (curated order), then the rest; unchanged version order
    // inside each block.
    final free = channel?.freeModels[cap] ?? const <String>[];
    final freeFirst = <String>[];
    final rest = <String>[];
    for (final m in merged) {
      (free.contains(m) ? freeFirst : rest).add(m);
    }
    return [...freeFirst, ...rest];
  }

  void _setModel(String channelId, String cap, String model) {
    final draft = _draft;
    if (draft == null) return;
    final account = draft.account(channelId) ??
        api.ProviderAccount(id: channelId, defaultVoice: _channelOf(channelId)?.defaultVoice ?? '');
    final models = Map<String, String>.of(account.selectedModels);
    if (model.isEmpty) {
      models.remove(cap);
    } else {
      models[cap] = model;
    }
    final next = account.copyWith(selectedModels: models);
    final previous = draft;
    setState(() {
      // A different model means a different download: the card's ready
      // state belongs to the old file until the new one is checked.
      if (channelId == 'local-llm' && cap == 'llm') {
        _modelReady.remove(channelId);
      }
      _draft = _withAccount(previous, next);
    });
    // A local LLM pick is a decision of its own: persist it now, the same way
    // route picks are (D-B6-7), so a system back or a process restart cannot
    // silently discard it.
    if (channelId == 'local-llm' && cap == 'llm') {
      unawaited(_persistLocalLlmPick(previous));
    }
  }

  Future<void> _persistLocalLlmPick(api.ProviderSettings previous) async {
    final attempted = _draft;
    if (attempted == null) return;
    try {
      final saved = await _api.saveSettings(attempted);
      if (!mounted) return;
      // A newer pick may have landed while the save was in flight; its own
      // save owns the document, so do not overwrite it with a stale reply.
      if (identical(_draft, attempted)) {
        setState(() => _draft = saved);
        await _refreshActive();
        await _refreshLocalLlmReady();
      }
    } catch (_) {
      if (!mounted) return;
      if (identical(_draft, attempted)) {
        setState(() => _draft = previous);
      }
      OmiFeedback.error(context, context.l10n.providerSaveFailed);
    }
  }

  /// The model the local LLM card runs: the one the user picked on the card,
  /// or the registry's default when nothing is picked (or the stored id is
  /// one this build no longer knows).
  String _localLlmModelId(api.ProviderSettings draft) {
    final selected = draft.account('local-llm')?.selectedModels['llm'] ?? '';
    return llm.localLlmModelOrFallback(selected).id;
  }

  /// The bytes the backend books a downloaded card with. The local LLM card
  /// reports the size of the model it actually has.
  int _modelSizeBytes(String channelId) {
    if (channelId == 'local-llm') {
      final draft = _draft;
      final selected = draft == null ? '' : _localLlmModelId(draft);
      return llm.localLlmModelOrFallback(selected).sizeBytes;
    }
    return models.kOnDeviceModelSizeBytes[channelId] ?? 0;
  }

  /// Re-checks the local LLM card's ready state after the user picked
  /// another model: the download of the old one says nothing about the new.
  Future<void> _refreshLocalLlmReady() async {
    final draft = _draft;
    if (draft == null) return;
    final ready = await llm.isLocalLlmModelDownloaded(_localLlmModelId(draft));
    if (!mounted) return;
    setState(() {
      if (ready) {
        _modelReady.add('local-llm');
      } else {
        _modelReady.remove('local-llm');
      }
    });
  }

  Future<void> _setRoute(String cap, String channelId) async {
    final draft = _draft;
    if (draft == null) return;
    final routes = Map<String, api.RouteChain>.of(draft.routing);
    final existing = routes[cap] ?? const api.RouteChain();
    // Picking a new primary must not drop the other steps of the chain
    // (D-B3-5): keep the old primary, then the old fallbacks, minus the new one.
    routes[cap] = api.RouteChain(
      primary: channelId,
      fallbacks: [
        if (existing.primary.isNotEmpty && existing.primary != channelId) existing.primary,
        ...existing.fallbacks,
      ].where((f) => f != channelId).toList(),
    );
    setState(() => _draft = api.ProviderSettings(
          version: draft.version,
          accounts: draft.accounts,
          routing: routes,
        ));
    // A route change is itself the user's decision: persist it now so leaving
    // the page (or a system back) cannot silently discard it the way it did
    // before the D-B6-7 fix. The saved document is written back so a rapid
    // second pick starts from the persisted state.
    try {
      final saved = await _api.saveSettings(_draft!);
      if (!mounted) return;
      setState(() => _draft = saved);
    } catch (_) {
      // Keep the in-memory choice; the bottom Save button is still the
      // fallback to persist it. Do not drop the page over a transient save
      // failure.
      if (!mounted) return;
      OmiFeedback.error(context, context.l10n.providerSaveFailed);
    }
  }

  void _clearRoute(String cap) {
    final draft = _draft;
    if (draft == null) return;
    final routes = Map<String, api.RouteChain>.of(draft.routing)..remove(cap);
    setState(() => _draft = api.ProviderSettings(
          version: draft.version,
          accounts: draft.accounts,
          routing: routes,
        ));
  }

  /// Picks a local engine for [cap] and makes it the primary route for that
  /// service, adding its card if this settings document lacks one.
  void _selectLocalEngine(String cap, String channelId) {
    final draft = _draft;
    if (draft == null) return;
    if (draft.account(channelId) == null) {
      final channel = _channelOf(channelId);
      setState(() => _draft = _withAccount(
            draft,
            api.ProviderAccount(id: channelId, defaultVoice: channel?.defaultVoice ?? ''),
          ));
    }
    unawaited(_setRoute(cap, channelId));
  }

  static api.ProviderSettings _withAccount(api.ProviderSettings settings, api.ProviderAccount account) {
    final accounts = <api.ProviderAccount>[];
    var replaced = false;
    for (final a in settings.accounts) {
      if (a.id == account.id) {
        accounts.add(account);
        replaced = true;
      } else {
        accounts.add(a);
      }
    }
    if (!replaced) accounts.add(account);
    return api.ProviderSettings(version: settings.version, accounts: accounts, routing: settings.routing);
  }

  Future<void> _saveKey(String channelId) async {
    final controller = _keyControllers[channelId];
    final key = controller?.text.trim() ?? '';
    if (key.isEmpty) return;
    try {
      final activated = await _api.setKey(channelId, key);
      if (!mounted) return;
      controller?.clear();
      if (activated) {
        final draft = _draft;
        final channel = _channelOf(channelId);
        setState(() {
          if (draft != null) {
            _draft = _withAccount(
              draft,
              draft.account(channelId) ?? api.ProviderAccount(id: channelId, defaultVoice: channel?.defaultVoice ?? ''),
            );
          }
          // The key is stored; the backend only lists the card once settings
          // are saved, so mark it active locally until then.
          if (channel != null) {
            final active = Map<String, List<String>>.of(_active);
            for (final cap in channel.capabilities) {
              final ids = List<String>.of(active[cap] ?? const <String>[]);
              if (!ids.contains(channelId)) ids.add(channelId);
              active[cap] = ids;
            }
            _active = active;
          }
        });
      }
      if (!mounted) return;
      OmiFeedback.confirm(context, context.l10n.providerKeySaved);
    } catch (_) {
      if (!mounted) return;
      OmiFeedback.error(context, context.l10n.providerSaveFailed);
    }
  }

  Future<void> _save({bool downloadModels = true}) async {
    final draft = _draft;
    if (draft == null) return;
    try {
      final saved = await _api.saveSettings(draft);
      if (!mounted) return;
      setState(() => _draft = saved);
      await _refreshActive();
      await _refreshLocalLlmReady();
      if (!mounted) return;
      OmiFeedback.confirm(context, context.l10n.providerSaved);
      if (downloadModels && widget.autoDownloadModels) {
        unawaited(_bootstrapModels(includeVoiceWake: false));
      }
    } catch (_) {
      if (!mounted) return;
      OmiFeedback.error(context, context.l10n.providerSaveFailed);
    }
  }

  /// The whole on-device queue: routed local engines (plus voiceprint/wake
  /// models in onboarding) download once, in the background, instead of each
  /// option carrying its own download button.
  Set<String> _pendingModels({required bool includeVoiceWake}) {
    final draft = _draft;
    if (draft == null) return const {};
    return requiredModelChannels(
      settings: draft,
      catalog: _catalog,
      ready: _modelReady,
      includeVoiceWake: includeVoiceWake,
    );
  }

  /// The model each card downloads. Only the local LLM card has a
  /// choice — the other cards' models are fixed by their catalog entry.
  Map<String, String> _modelByChannel() {
    final draft = _draft;
    if (draft == null) return const {};
    return {'local-llm': _localLlmModelId(draft)};
  }

  Future<void> _bootstrapModels({required bool includeVoiceWake}) async {
    final pending = _pendingModels(includeVoiceWake: includeVoiceWake);
    if (pending.isEmpty) return;
    try {
      await ModelBootstrap.instance.ensure(pending, modelByChannel: _modelByChannel());
      if (!mounted) return;
      await _load(keepDraft: true);
      if (mounted) OmiFeedback.confirm(context, context.l10n.providerModelDownloaded);
    } catch (_) {
      if (mounted) OmiFeedback.error(context, context.l10n.providerModelDownloadFailed);
    }
  }

  Future<void> _continueOnboarding() async {
    await _save(downloadModels: false);
    unawaited(_bootstrapModels(includeVoiceWake: true));
    widget.onContinue?.call();
  }

  void _skipOnboarding() {
    unawaited(_bootstrapModels(includeVoiceWake: true));
    widget.onSkip?.call();
  }

  String _capabilityLabel(String cap) => switch (cap) {
        'asr' => context.l10n.providerCapabilityAsr,
        'tts' => context.l10n.providerCapabilityTts,
        'llm' => context.l10n.providerCapabilityLlm,
        'realtime' => context.l10n.providerCapabilityRealtime,
        'vision' => context.l10n.providerCapabilityVision,
        'video' => context.l10n.providerCapabilityVideo,
        'embed' => context.l10n.providerCapabilityEmbed,
        _ => cap,
      };

  @override
  Widget build(BuildContext context) {
    final draft = _draft;
    return _loading
        ? const OmiLoadingState()
        : _error != null
            ? Column(
                children: [
                  Expanded(child: OmiErrorState(message: _error!, onRetry: _load)),
                  // Onboarding must stay skippable when the provider catalog cannot load.
                  if (widget.embedded && widget.onSkip != null)
                    Padding(
                      padding: const EdgeInsets.all(OmiSpacing.lg),
                      child: OmiButton.tertiary(
                        key: const ValueKey('provider_cards_skip'),
                        label: context.l10n.localOnboardingProvidersSkip,
                        expand: true,
                        onPressed: _skipOnboarding,
                      ),
                    ),
                ],
              )
            : ListView(
                padding: widget.embedded
                    ? const EdgeInsets.symmetric(horizontal: OmiSpacing.lg, vertical: OmiSpacing.md)
                    : const EdgeInsets.fromLTRB(OmiSpacing.lg, OmiSpacing.lg, OmiSpacing.lg, OmiSpacing.xxl),
                children: [
                  ..._cardSections(draft),
                  const SizedBox(height: OmiSpacing.xl),
                  _unifiedChannelSection(draft),
                  if (draft != null) ...[
                    const SizedBox(height: OmiSpacing.xl),
                    _modelBootstrapSection(),
                    const SizedBox(height: OmiSpacing.sm),
                    if (widget.onContinue != null) ...[
                      OmiButton(
                        key: const ValueKey('provider_cards_continue'),
                        label: context.l10n.continueButton,
                        expand: true,
                        onPressed: _continueOnboarding,
                      ),
                      OmiButton.tertiary(
                        key: const ValueKey('provider_cards_skip'),
                        label: context.l10n.localOnboardingProvidersSkip,
                        expand: true,
                        onPressed: _skipOnboarding,
                      ),
                    ] else
                      OmiButton(
                        key: const ValueKey('provider_cards_save'),
                        label: context.l10n.save,
                        expand: true,
                        onPressed: _save,
                      ),
                  ],
                ],
              );
  }

  List<Widget> _cardSections(api.ProviderSettings? draft) {
    if (draft == null) return const [];
    final widgets = <Widget>[
      OmiSectionHeader(
        context.l10n.providerCards,
        subtitle: context.l10n.providerCardsSubtitle,
      ),
    ];
    if (_catalog.any((c) => _isLocal(c.id))) {
      widgets.add(_localCardWidget(draft));
      widgets.add(const SizedBox(height: OmiSpacing.md));
    }
    // One card per supplier: every catalog channel, configured or not.
    // `custom` has no base-URL/capability editor yet, so it only appears when
    // settings already saved it.
    final suppliers = _catalog.where((c) => !_isLocal(c.id) && c.id != 'custom').toList();
    for (final channel in suppliers) {
      widgets.add(_cardWidget(channel, draft.account(channel.id)));
      widgets.add(const SizedBox(height: OmiSpacing.md));
    }
    final shown = suppliers.map((c) => c.id).toSet();
    for (final account in draft.accounts) {
      if (_isLocal(account.id) || shown.contains(account.id)) continue;
      widgets.add(_cardWidget(_channelOf(account.id), account));
      widgets.add(const SizedBox(height: OmiSpacing.md));
    }
    return widgets;
  }

  /// The single local card: one dropdown per local service plus the on-device
  /// downloads that serve no route (diarization, denoise, wake word, punct).
  Widget _localCardWidget(api.ProviderSettings draft) {
    final expanded = _expanded.contains(_localCardKey);
    return Container(
      key: const ValueKey('provider_card_local'),
      decoration: BoxDecoration(
        color: OmiColors.surface1,
        borderRadius: OmiRadius.lgAll,
        border: Border.all(color: OmiColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.transparent,
            child: ListTile(
              key: const ValueKey('provider_local_header'),
              onTap: () => setState(() {
                if (expanded) {
                  _expanded.remove(_localCardKey);
                } else {
                  _expanded.add(_localCardKey);
                }
              }),
              title: Text(context.l10n.providerLocalCard, style: OmiType.body),
              subtitle: Text(
                context.l10n.providerLocalCardSubtitle,
                style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
              ),
              trailing: Icon(
                expanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                color: OmiColors.textTertiary,
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, color: OmiColors.border),
            Padding(
              padding: const EdgeInsets.all(OmiSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final cap in _localCardCapabilities) _localServiceRow(draft, cap),
                  ..._localModelRows(draft),
                  ..._localUtilityRows(),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// One local service row: pick which local engine is the primary provider
  /// for [cap], then download its model when it needs one.
  Widget _localServiceRow(api.ProviderSettings draft, String cap) {
    final options = _catalog.where((c) => _isLocal(c.id) && c.capabilities.contains(cap)).toList();
    if (options.isEmpty) return const SizedBox.shrink();
    final primary = draft.routing[cap]?.primary ?? '';
    final selected = options.any((c) => c.id == primary) ? primary : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: OmiSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_capabilityLabel(cap), style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
          const SizedBox(height: OmiSpacing.xxs),
          TranscriptionDropdown<String>(
            key: ValueKey('provider_local_$cap'),
            value: selected,
            hint: '—',
            items: [
              DropdownMenuItem(
                value: '',
                child: Text(context.l10n.clearSelection, overflow: TextOverflow.ellipsis),
              ),
              for (final channel in options)
                DropdownMenuItem(
                  value: channel.id,
                  child: Text(channel.label, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) {
              if (v == null) return;
              if (v.isEmpty) {
                _clearRoute(cap);
              } else {
                _selectLocalEngine(cap, v);
              }
            },
          ),
        ],
      ),
    );
  }

  /// The model dropdowns of the local cards.
  ///
  /// The local card picks the primary engine per service; the model behind
  /// that engine is a second choice, and the card follows it: the ready
  /// state, the download and the activation all read the picked model.
  ///
  /// Only models the app can actually fetch are offered. A catalog entry
  /// without a downloader (whisper's 'base'/'small', the embedding
  /// alternatives) must not appear as a choice — picking it would promise a
  /// download that never arrives. So a row needs at least two downloadable
  /// models.
  ///
  /// Unlike the supplier cards, these rows are shown before the model is
  /// downloaded: picking the model is what the download is for.
  List<Widget> _localModelRows(api.ProviderSettings draft) {
    final widgets = <Widget>[];
    for (final channel in _catalog.where((c) => _isLocal(c.id))) {
      final account = draft.account(channel.id);
      if (account == null) continue;
      for (final cap in channel.capabilities) {
        final candidates = _candidates(account, cap).where((m) => llm.localLlmModel(m) != null).toList();
        if (candidates.length < 2) continue;
        widgets.add(_localModelRow(channel, account, cap, candidates));
      }
    }
    return widgets;
  }

  Widget _localModelRow(
    api.ProviderChannel channel,
    api.ProviderAccount account,
    String cap,
    List<String> candidates,
  ) {
    // An empty selection means "the card's default" (the first entry of the
    // list), the same rule the backend and the routing use.
    final selected = account.selectedModels[cap] ?? '';
    final value = selected.isNotEmpty && candidates.contains(selected) ? selected : '';
    return Padding(
      padding: const EdgeInsets.only(bottom: OmiSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            channel.label,
            style: OmiType.footnote.copyWith(color: OmiColors.textSecondary),
          ),
          const SizedBox(height: OmiSpacing.xxs),
          TranscriptionDropdown<String>(
            key: ValueKey('provider_local_model_${channel.id}_$cap'),
            value: value,
            hint: '—',
            items: [
              DropdownMenuItem(
                value: '',
                child: Text(
                  context.l10n.clearSelection,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              for (final m in candidates)
                DropdownMenuItem(
                  value: m,
                  child: Text(m, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) {
              if (v == null) return;
              _setModel(channel.id, cap, v);
            },
          ),
        ],
      ),
    );
  }

  List<Widget> _localUtilityRows() {
    final widgets = <Widget>[];
    for (final id in _localUtilityIds) {
      final channel = _channelOf(id);
      if (channel == null) continue;
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(top: OmiSpacing.sm, bottom: OmiSpacing.xxs),
          child: Row(
            children: [
              Expanded(child: Text(channel.label, style: OmiType.subhead)),
              Text(
                _modelReady.contains(id)
                    ? context.l10n.providerModelDownloaded
                    : context.l10n.providerModelNotDownloaded,
                style: OmiType.footnote.copyWith(
                  color: _modelReady.contains(id) ? OmiColors.success : OmiColors.textTertiary,
                ),
              ),
            ],
          ),
        ),
      );
      if (_modelReady.contains(id)) widgets.addAll(_cardSwitchRows(id));
    }
    return widgets;
  }

  /// One provider card: label, activation state, every service with a model
  /// dropdown, and the key field for channels that need one.
  Widget _cardWidget(api.ProviderChannel? descriptor, api.ProviderAccount? saved) {
    final channel = descriptor ??
        api.ProviderChannel(
          id: saved!.id,
          label: saved.label,
          capabilities: saved.capabilities.toList(),
          defaultVoice: saved.defaultVoice,
        );
    final account = saved ?? api.ProviderAccount(id: channel.id, defaultVoice: channel.defaultVoice);
    final label = channel.label.isNotEmpty ? channel.label : account.id;
    final needsKey = channel.requiresKey;
    final needsModel = channel.requiresModel;
    final activeIds = _active.values.expand((ids) => ids).toSet();
    var activated = !needsKey || activeIds.contains(account.id);
    if (needsModel && !_modelReady.contains(account.id)) activated = false;
    final expanded = _expanded.contains(account.id);
    final caps = (account.capabilities.isNotEmpty ? account.capabilities.toList() : channel.capabilities)
        .where(_cardCapabilities.contains)
        .toList()
      ..sort((a, b) => _cardCapabilities.indexOf(a).compareTo(_cardCapabilities.indexOf(b)));

    return Container(
      key: ValueKey('provider_card_${account.id}'),
      decoration: BoxDecoration(
        color: OmiColors.surface1,
        borderRadius: OmiRadius.lgAll,
        border: Border.all(color: OmiColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.transparent,
            child: ListTile(
              onTap: () {
                final willExpand = !expanded;
                setState(() {
                  if (expanded) {
                    _expanded.remove(account.id);
                  } else {
                    _expanded.add(account.id);
                  }
                });
                if (willExpand) unawaited(_discoverCard(account.id));
              },
              title: Text(label, style: OmiType.body),
              subtitle: Text(
                activated ? context.l10n.providerKeySaved : context.l10n.providerKeyMissing,
                style: OmiType.footnote.copyWith(
                  color: activated ? OmiColors.success : OmiColors.textTertiary,
                ),
              ),
              trailing: Icon(
                expanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                color: OmiColors.textTertiary,
              ),
            ),
          ),
          if (expanded) ...[
            Divider(height: 1, color: OmiColors.border),
            Padding(
              padding: const EdgeInsets.all(OmiSpacing.md),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_modelReady.contains(account.id)) ..._cardSwitchRows(account.id),
                  if (activated)
                    for (final cap in caps) _modelRow(account, cap),
                  if (needsKey && !activated) ...[
                    const SizedBox(height: OmiSpacing.sm),
                    TextField(
                      key: ValueKey('provider_key_field_${account.id}'),
                      controller: _keyControllers.putIfAbsent(account.id, () => TextEditingController()),
                      obscureText: true,
                      style: OmiType.subhead,
                      decoration: transcriptionInputDecoration(
                        hint: context.l10n.providerApiKeyHint,
                        suffixIcon: IconButton(
                          icon: const Icon(Icons.check, size: 18),
                          onPressed: () => _saveKey(account.id),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// Switches a card carries once its model is present. `local-denoise`
  /// writes to the backend (`audio_denoise`, applied by `/v4/listen`);
  /// `local-kws` is an app preference read by the wake listener, and its card
  /// also edits the wake phrase.
  List<Widget> _cardSwitchRows(String id) => switch (id) {
        'local-denoise' => [
            _switchRow(
              key: 'provider_flag_audio_denoise',
              label: context.l10n.providerDenoiseToggle,
              value: _flags['audio_denoise'] ?? false,
              onChanged: (v) async {
                try {
                  final flags = await _api.setFlag('audio_denoise', v);
                  if (mounted) setState(() => _flags = flags);
                } catch (_) {
                  if (mounted) OmiFeedback.error(context, context.l10n.providerSaveFailed);
                }
              },
            ),
          ],
        'local-kws' => [
            _switchRow(
              key: 'provider_flag_kws',
              label: context.l10n.providerKwsToggle,
              subtitle: SharedPreferencesUtil().wakeWordDisplay,
              value: _kwsEnabled,
              // The wake word may only run with an owner voiceprint: without
              // one the gate refuses every wake.
              enabled: _voiceprintReady,
              onChanged: (v) async {
                setState(() => _kwsEnabled = v);
                await SharedPreferencesUtil().setKwsEnabled(v);
                await WakeKwsRuntime.instance?.sync();
              },
            ),
            if (!_voiceprintReady) _voiceprintHint(),
            WakeWordEditor(
              display: SharedPreferencesUtil().wakeWordDisplay,
              tokens: SharedPreferencesUtil().wakeWordTokens,
              modelTokens: _kwsModelTokens,
              onSave: (display, tokens) async {
                await SharedPreferencesUtil().setWakeWordDisplay(display);
                await SharedPreferencesUtil().setWakeWordTokens(tokens);
                if (mounted) OmiFeedback.confirm(context, context.l10n.wakeWordSaved);
              },
              onError: (message) {
                if (mounted) OmiFeedback.error(context, message);
              },
            ),
          ],
        _ => const [],
      };

  /// The wake word needs an owner voiceprint. The hint says which of the
  /// two cases it is: never enrolled, or enrolled and then deleted.
  Widget _voiceprintHint() {
    return Padding(
      padding: const EdgeInsets.only(bottom: OmiSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _kwsEnabled ? context.l10n.voiceprintSettingsWakeMissing : context.l10n.wakeVoiceprintRequiredHint,
            style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
          ),
          const SizedBox(height: OmiSpacing.xs),
          OmiButton(
            key: const ValueKey('provider_kws_record_voiceprint'),
            label: context.l10n.ownerVoiceprintTitle,
            variant: OmiButtonVariant.secondary,
            onPressed: () => routeToPage(context, const OwnerVoiceprintPage()),
          ),
        ],
      ),
    );
  }

  Widget _switchRow({
    required String key,
    required String label,
    String? subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
    bool enabled = true,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: OmiSpacing.md),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: enabled ? OmiType.subhead : OmiType.subhead.copyWith(color: OmiColors.textTertiary),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(subtitle, style: OmiType.footnote.copyWith(color: OmiColors.textTertiary)),
                ],
              ],
            ),
          ),
          OmiSwitch(
            key: ValueKey(key),
            value: value,
            onChanged: enabled ? onChanged : null,
          ),
        ],
      ),
    );
  }

  Widget _modelRow(api.ProviderAccount account, String cap) {
    final candidates = _candidates(account, cap);
    final free = _channelOf(account.id)?.freeModels[cap] ?? const <String>[];
    final selected = account.selectedModels[cap] ?? '';
    // Empty means "use the newest static default"; the menu's Default row is
    // the only way back to it once a model has been pinned.
    final value = selected.isNotEmpty && candidates.contains(selected) ? selected : '';
    return Padding(
      padding: const EdgeInsets.only(bottom: OmiSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_capabilityLabel(cap), style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
          const SizedBox(height: OmiSpacing.xxs),
          if (candidates.isEmpty)
            Text(
              account.defaultVoice.isNotEmpty && cap == 'tts' ? account.defaultVoice : '—',
              style: OmiType.subhead.copyWith(color: OmiColors.textTertiary),
            )
          else
            TranscriptionDropdown<String>(
              key: ValueKey('provider_model_${account.id}_$cap'),
              value: value,
              items: [
                DropdownMenuItem(
                  value: '',
                  child: Text(context.l10n.clearSelection, overflow: TextOverflow.ellipsis),
                ),
                for (final m in candidates)
                  DropdownMenuItem(
                    value: m,
                    child: Text(
                      free.contains(m) ? '$m · ${context.l10n.free}' : m,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (v) {
                if (v != null) _setModel(account.id, cap, v);
              },
            ),
        ],
      ),
    );
  }

  /// One background queue for every on-device model this page needs. Shows the
  /// pending list and, when idle, a single download action.
  Widget _modelBootstrapSection() {
    final includeVoiceWake = widget.onContinue != null;
    final pending = _pendingModels(includeVoiceWake: includeVoiceWake);
    return AnimatedBuilder(
      animation: Listenable.merge([ModelBootstrap.instance.current, ModelBootstrap.instance.fraction]),
      builder: (context, _) {
        final current = ModelBootstrap.instance.current.value;
        if (current == null && pending.isEmpty) return const SizedBox.shrink();
        final percent = (ModelBootstrap.instance.fraction.value * 100).round();
        return Padding(
          padding: const EdgeInsets.only(bottom: OmiSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (current != null) ...[
                Text(
                  '${context.l10n.providerModelDownloading} $current  $percent%',
                  style: OmiType.footnote.copyWith(color: OmiColors.textSecondary),
                ),
                const SizedBox(height: OmiSpacing.xxs),
                LinearProgressIndicator(
                  key: const ValueKey('provider_models_progress'),
                  value: ModelBootstrap.instance.fraction.value,
                  minHeight: 4,
                ),
              ] else ...[
                Text(
                  '${context.l10n.providerModelNotDownloaded}: '
                  '${pending.map((id) => _channelOf(id)?.label ?? id).join('、')}',
                  style: OmiType.footnote.copyWith(color: OmiColors.textTertiary),
                ),
                const SizedBox(height: OmiSpacing.xs),
                OmiButton(
                  key: const ValueKey('provider_models_download'),
                  label: context.l10n.providerModelDownload,
                  variant: OmiButtonVariant.secondary,
                  expand: true,
                  onPressed: () => _bootstrapModels(includeVoiceWake: includeVoiceWake),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  /// Unified channel: one dropdown per routed service listing only activated
  /// providers.
  Widget _unifiedChannelSection(api.ProviderSettings? draft) {
    if (draft == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OmiSectionHeader(
          context.l10n.providerUnifiedChannel,
          subtitle: context.l10n.providerUnifiedChannelSubtitle,
        ),
        for (final cap in _routedCapabilities) _routeRow(draft, cap),
      ],
    );
  }

  Widget _routeRow(api.ProviderSettings draft, String cap) {
    final activeIds = _active[cap] ?? const <String>[];
    final current = draft.routing[cap]?.primary ?? '';
    final selected = activeIds.contains(current) ? current : '';
    return Padding(
      padding: const EdgeInsets.only(bottom: OmiSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_capabilityLabel(cap), style: OmiType.footnote.copyWith(color: OmiColors.textSecondary)),
          const SizedBox(height: OmiSpacing.xxs),
          if (activeIds.isEmpty)
            Text(context.l10n.providerNoActiveProviders,
                style: OmiType.footnote.copyWith(color: OmiColors.textTertiary))
          else
            TranscriptionDropdown<String>(
              key: ValueKey('provider_route_$cap'),
              value: selected.isEmpty ? null : selected,
              hint: '—',
              items: [
                for (final id in activeIds)
                  DropdownMenuItem(
                    value: id,
                    child: Text(_channelOf(id)?.label ?? id, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (v) {
                if (v != null) unawaited(_setRoute(cap, v));
              },
            ),
        ],
      ),
    );
  }
}
