import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/utils/analytics/analytics_adapter.dart';
import 'package:omi/utils/debug_log_manager.dart';
import 'package:omi/utils/platform/platform_service.dart';

/// One flag answered by 小蜗's own flag store (`GET /v1/flags`).
typedef OmiFlag = ({bool enabled, String? variant, String? payloadJson});

/// Local-only analytics adapter that used to ride PostHog. PostHog was removed
/// with the external SDKs (owner's 2026-12-09 decision): events, identity and
/// flags are answered entirely on-device — events go to the local debug log,
/// feature flags come from 小蜗's own store, and nothing leaves the device. The
/// [AnalyticsAdapter] interface family is unchanged so the manager and every
/// call site keep their shape.
class LocalLogAnalyticsAdapter
    implements
        AnalyticsResolvedFlagAdapter,
        AnalyticsAdapter,
        AnalyticsDeliveryAdapter,
        AnalyticsIdentityAdapter,
        AnalyticsFeatureFlagAdapter,
        AnalyticsBooleanFlagAdapter {
  LocalLogAnalyticsAdapter({
    this.omiFlags,
    this.exposedFlags = const {},
  });

  /// 小蜗 is the only flag authority. A failed refresh keeps this account's last
  /// answer; a missing key is unknown and each caller applies its own default.
  final Future<Map<String, OmiFlag>?> Function()? omiFlags;
  Map<String, OmiFlag> _omi = const {};

  /// Flag keys whose answer rides on every event as `$feature/<key>`. Kept for
  /// interface parity; the local log stamps them too so a product metric can be
  /// compared between the accounts a rollout admits and the rest.
  final Set<String> exposedFlags;

  void _stampExposure(Map<String, OmiFlag> flags) {
    for (final key in exposedFlags) {
      final flag = flags[key];
      DebugLogManager.logEvent('analytics_flag_exposure', {
        'key': key,
        'value': flag == null ? null : (flag.enabled ? (flag.variant ?? true) : false),
      });
    }
  }

  int _identityGeneration = 0;
  String? _flagIdentity;
  String? _currentIdentity;

  void _identityChanged(String? identity, {bool reset = false}) {
    if (!reset && identity == _flagIdentity) return;
    _flagIdentity = identity;
    _currentIdentity = identity;
    _identityGeneration++;
    _omi = const {};
    _stampExposure(const {});
  }

  bool _initialized = false;
  bool _localEnabled = true;

  @override
  bool get isInitialized => _initialized;

  @override
  Future<void> init() async {
    if (_initialized) return;
    final preferences = await SharedPreferences.getInstance();
    // Honour the existing product-analytics consent flag; the local log is the
    // only sink, but an opted-out account must still not accrue events.
    _localEnabled = preferences.getBool('product_analytics_enabled') ?? true;
    _initialized = true;
  }

  @override
  void identify({required String userId, Map<String, Object>? userProperties}) {
    _identityChanged(userId);
    _log('analytics_identify', {'user_id': userId, ...?userProperties});
  }

  @override
  void alias({required String newUserId}) {
    _log('analytics_alias', {'alias': newUserId});
  }

  @override
  void track({required String eventName, Map<String, Object>? properties}) {
    _log(eventName, properties);
  }

  @override
  Future<void> deliver({required String eventName, required Map<String, Object> properties}) async {
    _log(eventName, properties);
  }

  void _log(String eventName, Map<String, Object>? properties) {
    if (!_initialized || !_localEnabled) return;
    DebugLogManager.logEvent('analytics', {
      'event': eventName,
      if (_currentIdentity != null) 'identity': _currentIdentity,
      ...?properties,
    });
  }

  @override
  bool isBooleanFeatureEnabledCached(String key) {
    final omi = _omi[key];
    if (omi != null) return omi.enabled && omi.variant == null;
    return false;
  }

  @override
  Future<bool> isBooleanFeatureEnabled(String key) async {
    final omi = _omi[key];
    if (omi != null) return omi.enabled && omi.variant == null;
    return false;
  }

  @override
  Future<bool?> resolvedFeatureEnabled(String key) async => _omi[key]?.enabled;

  @override
  Future<bool> isFeatureEnabled(String key) async => _omi[key]?.enabled ?? false;

  @override
  Future<String?> getFeatureFlagVariant(String key) async {
    final omi = _omi[key];
    return omi?.enabled == true ? omi?.variant : null;
  }

  /// Refreshes only 小蜗's store.
  @override
  Future<bool> reloadFeatureFlags() => _reloadOmiFlags();

  /// A failed or superseded fetch keeps the previous 小蜗 answer for this identity.
  Future<bool> _reloadOmiFlags() async {
    final fetch = omiFlags;
    if (fetch == null) return false;
    final generation = _identityGeneration;
    try {
      final flags = await fetch();
      if (flags == null || generation != _identityGeneration) return false;
      _omi = Map.unmodifiable(flags);
      _stampExposure(_omi);
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Object?> getFeatureFlagPayload(String key) async {
    final omi = _omi[key];
    if (omi != null) {
      final raw = omi.payloadJson;
      if (!omi.enabled || raw == null) return null;
      try {
        return jsonDecode(raw);
      } on FormatException {
        return raw;
      }
    }
    return null;
  }

  @override
  Future<String> settleIdentity(String? identity, {required bool reset}) async {
    _identityChanged(identity, reset: reset);
    // The local distinct id is the identity itself; there is no SDK to read.
    return identity ?? 'local-anonymous';
  }

  @override
  void registerSuperProperties(Map<String, Object> properties) {
    _log('analytics_super_properties', Map<String, Object>.of(properties));
  }

  @override
  void setInteractionContext({String? screenName, required String target}) {
    _log('analytics_interaction_context', {
      if (screenName != null) 'screen': screenName,
      'target': target,
    });
  }

  @override
  void enable() {
    _localEnabled = true;
  }

  @override
  void disable() {
    _localEnabled = false;
  }

  @override
  void reset() {
    _identityChanged(null, reset: true);
    _log('analytics_reset', const {});
  }
}
