import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:omi/services/pending_work/pending_work_store.dart';
import 'package:omi/services/onboarding_sync_runtime.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/env/env.dart';
import 'package:omi/env/environment_profile.dart';
import 'package:omi/env/local_fork.dart';
import 'package:omi/flavors.dart';
import 'package:omi/services/auth/auth_token_result.dart';
import 'package:omi/services/siri_integration.dart';
import 'package:omi/utils/logger.dart';
import 'package:omi/utils/platform/platform_manager.dart';

/// The single local identity: uid/authToken backed by SharedPreferences.
///
/// The 小蜗 build has no account UI and one invisible principal
/// (`OMI_LOCAL_FORK=true`, embedded backend), so no token gateway talks to a
/// remote identity plane — the external SDKs (Firebase/Google/Apple login)
/// were removed per the owner's 2026-12-09 decision. [AuthService]'s
/// refresh/expiry/session logic above the gateway is unchanged and runs
/// entirely against persisted local state, which is what keeps every
/// authenticated HTTP client and the backend's Bearer checks working with no
/// remote dependency.
final class _LocalTokenGateway implements AuthTokenGateway {
  @override
  AuthUserSnapshot? get currentUser {
    final prefs = SharedPreferencesUtil();
    final uid = prefs.uid;
    if (uid.isEmpty) return null;
    return AuthUserSnapshot(
      uid: uid,
      email: prefs.email.isEmpty ? null : prefs.email,
      displayName: prefs.fullName.isEmpty ? null : prefs.fullName,
      isAnonymous: false,
    );
  }

  @override
  Future<RefreshedAuthToken?> forceRefresh() async {
    final prefs = SharedPreferencesUtil();
    final uid = prefs.uid;
    if (uid.isEmpty) return null;
    final token = prefs.authToken;
    return RefreshedAuthToken(
      token: token.isEmpty ? uid : token,
      expirationTime: DateTime.now().add(const Duration(days: 1)),
    );
  }

  @override
  Future<void> signOut() async {
    // The local principal marker stays; a cleared token leaves the next
    // refresh to re-establish the local Bearer. There is no remote session to
    // revoke.
    SharedPreferencesUtil().authToken = '';
  }
}

class AuthService {
  static final AuthService _instance = AuthService._internal();
  static AuthService get instance => _instance;

  AuthService._internal()
      : _tokenGateway = _LocalTokenGateway(),
        _refreshAttemptTimeout = _defaultRefreshAttemptTimeout,
        _refreshDelay = _defaultRefreshDelay,
        _recordTelemetry = _recordProductionTelemetry,
        _telemetryContextProvider = _productionTelemetryContext,
        _prepareSiriSignOut = SiriIntegration.current.prepareForSignOut,
        _siriPreparationTimeout = const Duration(seconds: 2),
        _localDevProfileBuild = kLocalDevProfileBuild,
        _clock = DateTime.now;

  @visibleForTesting
  AuthService.forTesting({
    required AuthTokenGateway tokenGateway,
    AuthRefreshDelay? refreshDelay,
    Duration? refreshAttemptTimeout,
    AuthTelemetryRecorder? recordTelemetry,
    AuthTelemetryContextProvider? telemetryContextProvider,
    Future<void> Function()? prepareSiriSignOut,
    Duration siriPreparationTimeout = const Duration(seconds: 2),
    bool localDevProfileBuild = false,
    DateTime Function()? clock,
  })  : _tokenGateway = tokenGateway,
        _refreshAttemptTimeout = refreshAttemptTimeout ?? _defaultRefreshAttemptTimeout,
        _refreshDelay = refreshDelay ?? _defaultRefreshDelay,
        _recordTelemetry = recordTelemetry ?? ((eventName, properties) {}),
        _telemetryContextProvider = telemetryContextProvider ?? (() => const {}),
        _prepareSiriSignOut = prepareSiriSignOut ?? (() async {}),
        _siriPreparationTimeout = siriPreparationTimeout,
        _localDevProfileBuild = localDevProfileBuild,
        _clock = clock ?? DateTime.now;

  /// Replaces the default local token gateway. Kept for tests that inject a
  /// synthetic principal at this I/O boundary.
  static void installLocalHarnessTokenGateway(AuthTokenGateway gateway) {
    _instance._tokenGateway = gateway;
  }

  static const int _maxRefreshAttempts = 3;

  /// Per-attempt ceiling on the token refresh. [forceRefresh] runs entirely
  /// against local state in the 小蜗 build, so it never hits the network, but
  /// a test-injected gateway may. Bounded so an injected stall cannot freeze
  /// every authenticated request.
  static const Duration _defaultRefreshAttemptTimeout = Duration(seconds: 8);
  static const List<Duration> _refreshRetryDelays = [Duration(milliseconds: 200), Duration(milliseconds: 500)];

  static Future<void> _defaultRefreshDelay(Duration duration) => Future<void>.delayed(duration);

  AuthTokenGateway _tokenGateway;
  final Duration _refreshAttemptTimeout;
  final AuthRefreshDelay _refreshDelay;
  final AuthTelemetryRecorder _recordTelemetry;
  final AuthTelemetryContextProvider _telemetryContextProvider;
  final Future<void> Function() _prepareSiriSignOut;
  final Duration _siriPreparationTimeout;

  /// A `--dart-define=OMI_APP_PROFILE=local_dev` build ([kLocalDevProfileBuild]).
  final bool _localDevProfileBuild;
  final DateTime Function() _clock;

  Future<void> _prepareSiriBestEffort() async {
    try {
      await _prepareSiriSignOut().timeout(_siriPreparationTimeout);
    } catch (error) {
      Logger.debug('Siri sign-out preparation deferred: ${error.runtimeType}');
    }
  }

  final StreamController<AuthSessionExpiredEvent> _sessionExpiredController =
      StreamController<AuthSessionExpiredEvent>.broadcast(sync: true);
  final StreamController<int> _sessionGenerationController = StreamController<int>.broadcast(sync: true);
  Future<AuthTokenResult>? _refreshInFlight;
  Future<void>? _expireSessionInFlight;
  Object? _expirationOwner;
  bool _sessionExpired = false;
  int _sessionGeneration = 0;
  String? _refreshUserUid;

  Stream<AuthSessionExpiredEvent> get sessionExpiredEvents => _sessionExpiredController.stream;

  Stream<int> get sessionGenerationEvents => _sessionGenerationController.stream;

  /// The current principal, resolved fresh from the local identity gateway.
  AuthUserSnapshot? get currentUser => _tokenGateway.currentUser;

  AuthSessionSnapshot? captureSessionSnapshot({String? expectedUid}) {
    handleAuthUserChanged(_tokenGateway.currentUser?.uid);
    final user = _tokenGateway.currentUser;
    if (_sessionExpired || user == null || user.isAnonymous) return null;
    if (expectedUid != null && user.uid != expectedUid) return null;
    return AuthSessionSnapshot(ownerUid: user.uid, generation: _sessionGeneration);
  }

  bool isSessionSnapshotCurrent(AuthSessionSnapshot snapshot) {
    final user = _tokenGateway.currentUser;
    return !_sessionExpired &&
        user != null &&
        !user.isAnonymous &&
        user.uid == snapshot.ownerUid &&
        _sessionGeneration == snapshot.generation;
  }

  static void _recordProductionTelemetry(String eventName, Map<String, dynamic> properties) {
    PlatformManager.instance.analytics.track(eventName, properties: properties);
  }

  static Map<String, dynamic> _productionTelemetryContext() => {
        'platform': PlatformManager.instance.platform,
        'app_version': PlatformManager.instance.appVersion,
        'release_channel': Env.isTestFlight ? 'testflight' : (F.env == Environment.prod ? 'app_store' : 'dev'),
      };

  /// The local build is always signed in as its single principal.
  bool isSignedIn() {
    final user = _tokenGateway.currentUser;
    return user != null && !user.isAnonymous;
  }

  void handleAuthUserChanged(String? uid) {
    if (_refreshUserUid == uid) return;
    _refreshUserUid = uid;
    _invalidateRefreshes();
  }

  void markAuthenticatedUser(String uid) {
    _refreshUserUid = uid;
    _sessionExpired = false;
    _invalidateRefreshes();
  }

  void _clearCachedAuth() {
    SharedPreferencesUtil().authToken = '';
    SharedPreferencesUtil().tokenExpirationTime = 0;
  }

  void _clearCachedIdentityAndAuth() {
    SharedPreferencesUtil().clearUserDisplayCache();
  }

  Future<void> signOut() => runAccountMutation(() async {
        await _prepareSiriBestEffort();
        _invalidateRefreshes();
        _tokenGateway.signOut();
      });

  void _invalidateRefreshes() {
    PendingWorkStore.instance.reset();
    _sessionGeneration++;
    _refreshInFlight = null;
    _sessionGenerationController.add(_sessionGeneration);
  }

  /// Compatibility for sign-in/onboarding callers that only need the token.
  /// Authenticated HTTP must use [refreshIdToken] so failure classes are kept.
  Future<String?> getIdToken() async {
    final result = await refreshIdToken();
    switch (result) {
      case AuthTokenSuccess(:final token):
        return token;
      case AuthTokenMissingToken():
        await expireSession(const AuthSessionExpiredEvent(reason: AuthSessionExpirationReason.missingToken));
        break;
      case AuthTokenTerminalFailure(:final code):
        await expireSession(
          AuthSessionExpiredEvent(reason: AuthSessionExpirationReason.terminalTokenFailure, code: code),
        );
        break;
      case AuthTokenMissingUser():
        break;
      case AuthTokenTransientFailure():
        _scheduleLocalDevRecovery();
        break;
    }
    return null;
  }

  bool _localDevRecoveryInFlight = false;
  DateTime? _localDevRecoveryNotBefore;

  /// Minimum gap between two local session re-initializations.
  @visibleForTesting
  static const Duration localDevRecoveryInterval = Duration(seconds: 10);

  /// With a local token gateway a failed refresh is a local-state problem, not
  /// a remote re-authentication. Re-establish the local Bearer out of band.
  void _scheduleLocalDevRecovery() {
    if (!_localDevProfileBuild) return;
    if (_localDevRecoveryInFlight) return;
    final notBefore = _localDevRecoveryNotBefore;
    if (notBefore != null && _clock().isBefore(notBefore)) return;
    final uid = _tokenGateway.currentUser?.uid;
    if (uid == null || uid.isEmpty) return;
    final generation = _sessionGeneration;
    _localDevRecoveryInFlight = true;
    unawaited(
      Future<void>.delayed(Duration.zero, () async {
        try {
          if (await _recoverLocalSession(uid, generation)) {
            Logger.debug('local: session re-initialized; the next request will use it');
          }
        } catch (e) {
          Logger.debug('local: re-init failed: $e');
        } finally {
          _localDevRecoveryInFlight = false;
          _localDevRecoveryNotBefore = _clock().add(localDevRecoveryInterval);
        }
      }),
    );
  }

  Future<bool> _recoverLocalSession(String uid, int generation) async {
    bool stillCurrent() =>
        !_sessionExpired && _tokenGateway.currentUser?.uid == uid && _sessionGeneration == generation;
    if (!stillCurrent()) return false;
    final minted = await runAccountMutation(() async {
      if (!stillCurrent()) return false;
      final refreshed = await _tokenGateway.forceRefresh();
      final token = refreshed?.token;
      if (token == null || token.isEmpty) return false;
      if (!stillCurrent()) return false;
      SharedPreferencesUtil().authToken = token;
      SharedPreferencesUtil().tokenExpirationTime = refreshed?.expirationTime?.millisecondsSinceEpoch ?? 0;
      _sessionExpired = false;
      markAuthenticatedUser(uid);
      return true;
    });
    return minted == true;
  }

  Future<AuthTokenResult> refreshIdToken() {
    if (_sessionExpired) {
      return Future<AuthTokenResult>.value(const AuthTokenMissingUser());
    }
    final currentUid = _tokenGateway.currentUser?.uid;
    if (_refreshUserUid != currentUid) {
      _refreshUserUid = currentUid;
      _invalidateRefreshes();
    }
    final inFlight = _refreshInFlight;
    if (inFlight != null) return inFlight;

    final generation = _sessionGeneration;
    final refresh = _refreshIdTokenWithRetries(generation, currentUid);
    _refreshInFlight = refresh;
    unawaited(
      refresh.then<void>(
        (result) {
          if (identical(_refreshInFlight, refresh)) _refreshInFlight = null;
        },
        onError: (Object error, StackTrace stackTrace) {
          if (identical(_refreshInFlight, refresh)) _refreshInFlight = null;
        },
      ),
    );
    return refresh;
  }

  Future<AuthTokenResult> _refreshIdTokenWithRetries(int generation, String? expectedUid) async {
    if (generation != _sessionGeneration) return const AuthTokenMissingUser();
    if (expectedUid == null || _tokenGateway.currentUser?.uid != expectedUid) {
      Logger.debug('refreshIdToken: currentUser is null');
      _clearCachedAuth();
      return const AuthTokenMissingUser();
    }

    AuthTokenResult? lastRetryableFailure;
    for (var attempt = 0; attempt < _maxRefreshAttempts; attempt++) {
      if (generation != _sessionGeneration) return const AuthTokenMissingUser();
      final result = await _refreshIdTokenOnce(generation, expectedUid);
      if (result is! AuthTokenTransientFailure && result is! AuthTokenMissingToken) {
        if (result is AuthTokenTerminalFailure) {
          _recordRefreshFailure(failureClass: 'terminal', code: result.code);
        }
        return result;
      }
      lastRetryableFailure = result;
      if (attempt < _refreshRetryDelays.length) {
        await _refreshDelay(_refreshRetryDelays[attempt]);
      }
    }
    if (lastRetryableFailure is AuthTokenTransientFailure) {
      _recordRefreshFailure(failureClass: lastRetryableFailure.failureClass, code: lastRetryableFailure.code);
      if (_localDevProfileBuild) _scheduleLocalDevRecovery();
    } else if (lastRetryableFailure is AuthTokenMissingToken) {
      _recordRefreshFailure(failureClass: 'missing_token');
    }
    return lastRetryableFailure!;
  }

  Future<AuthTokenResult> _refreshIdTokenOnce(int generation, String expectedUid) async {
    try {
      final refreshed = await _tokenGateway.forceRefresh().timeout(_refreshAttemptTimeout);
      if (generation != _sessionGeneration || _tokenGateway.currentUser?.uid != expectedUid) {
        return const AuthTokenMissingUser();
      }
      final token = refreshed?.token;
      if (token == null || token.isEmpty) {
        Logger.debug('refreshIdToken: token refresh returned no token');
        return const AuthTokenMissingToken();
      }

      final user = _tokenGateway.currentUser;
      if (user == null || user.uid != expectedUid) {
        _clearCachedAuth();
        return const AuthTokenMissingUser();
      }

      SharedPreferencesUtil().uid = user.uid;
      SharedPreferencesUtil().tokenExpirationTime = refreshed?.expirationTime?.millisecondsSinceEpoch ?? 0;
      SharedPreferencesUtil().authToken = token;
      if (SharedPreferencesUtil().email.isEmpty) {
        SharedPreferencesUtil().email = user.email ?? '';
      }
      if (SharedPreferencesUtil().givenName.isEmpty) {
        final nameParts = user.displayName?.split(' ') ?? const <String>[];
        SharedPreferencesUtil().givenName = nameParts.isEmpty ? '' : nameParts.first;
        SharedPreferencesUtil().familyName = nameParts.length > 1 ? nameParts[1] : '';
      }
      _sessionExpired = false;
      return AuthTokenSuccess(token: token, expirationTime: refreshed?.expirationTime);
    } on TimeoutException {
      if (generation != _sessionGeneration) return const AuthTokenMissingUser();
      Logger.debug('refreshIdToken: forceRefresh timed out after $_refreshAttemptTimeout');
      return const AuthTokenTransientFailure(failureClass: 'refresh_timeout');
    } on AuthTokenTerminalException catch (e) {
      if (generation != _sessionGeneration) return const AuthTokenMissingUser();
      Logger.debug('refreshIdToken: terminal token failure: ${e.code}');
      _clearCachedAuth();
      return AuthTokenTerminalFailure(code: e.code);
    } catch (e) {
      if (generation != _sessionGeneration) return const AuthTokenMissingUser();
      Logger.debug('refreshIdToken: token refresh failed transiently: ${e.runtimeType}');
      return const AuthTokenTransientFailure(failureClass: 'transient');
    }
  }

  void _recordRefreshFailure({required String failureClass, String? code}) {
    _recordTelemetry('auth_token_refresh_failed', {
      'failure_class': failureClass,
      'code': code ?? failureClass,
      ..._telemetryContextProvider(),
    });
  }

  void recordAuthenticatedRequest401({required bool recovered, required String outcome}) {
    _recordTelemetry('authenticated_request_401', {
      'recovered': recovered,
      'outcome': outcome,
      ..._telemetryContextProvider(),
    });
  }

  Future<void> _accountMutationTail = Future<void>.value();

  Future<T> runAccountMutation<T>(Future<T> Function() mutation) {
    final pending = _accountMutationTail.then((_) => mutation());
    _accountMutationTail = pending.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return pending;
  }

  Future<void> expireSession(AuthSessionExpiredEvent event) {
    final inFlight = _expireSessionInFlight;
    if (_sessionExpired) return inFlight ?? Future<void>.value();

    final ownerUid = _tokenGateway.currentUser?.uid;
    final owner = Object();
    _expirationOwner = owner;
    _sessionExpired = true;
    _invalidateRefreshes();
    final generation = _sessionGeneration;
    _clearCachedIdentityAndAuth();
    _sessionExpiredController.add(event);
    final expiration = _runSessionExpiration(ownerUid, generation, owner);
    _expireSessionInFlight = expiration;
    return expiration;
  }

  Future<void> _runSessionExpiration(String? ownerUid, int generation, Object owner) async {
    await _prepareSiriBestEffort();
    try {
      await runAccountMutation(() async {
        if (_sessionGeneration != generation ||
            _tokenGateway.currentUser?.uid != ownerUid ||
            !identical(_expirationOwner, owner)) {
          return;
        }
        await _tokenGateway.signOut();
      });
    } catch (e) {
      Logger.debug('expireSession: local sign-out failed: ${e.runtimeType}');
    } finally {
      if (identical(_expirationOwner, owner)) {
        _expireSessionInFlight = null;
        _expirationOwner = null;
      }
    }
  }

  /// The local fork build signs in as [uid] (default [localForkUid]) by
  /// writing the persisted local identity — no OAuth, no token mint. Returns
  /// the local principal.
  Future<AuthUserSnapshot?> signInWithLocalDevToken({String uid = 'local-dev-user'}) async {
    if (Env.profile != AppEnvironmentProfile.localDev) {
      throw StateError('Local development sign-in is only available in the local_dev profile.');
    }
    await runAccountMutation(() async {
      markAuthenticatedUser(uid);
      SharedPreferencesUtil().uid = uid;
      if (SharedPreferencesUtil().authToken.isEmpty) SharedPreferencesUtil().authToken = uid;
      SharedPreferencesUtil().tokenExpirationTime = DateTime.now().millisecondsSinceEpoch;
    });
    Logger.debug('Local identity sign-in successful');
    return AuthUserSnapshot(uid: uid);
  }

  /// The local build owns its onboarding state; the embedded backend reports
  /// the account-completed stub, which would skip the local three-page flow.
  Future<void> restoreOnboardingState() async {
    if (localFork) return;
    try {
      OnboardingSyncRuntime.wake();
      final session = captureSessionSnapshot();
      if (session == null) return;
      await OnboardingSyncRuntime.service.flush();
    } catch (e) {
      Logger.debug('restoreOnboardingState failed: $e');
    }
  }

  void updateGivenName(String fullName) {
    final parts = fullName.trim().split(RegExp(r'\s+'));
    SharedPreferencesUtil().givenName = parts.isEmpty ? '' : parts.first;
    if (parts.length > 1) SharedPreferencesUtil().familyName = parts.sublist(1).join(' ');
  }
}
