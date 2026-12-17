import 'dart:async';

import 'package:url_launcher/url_launcher.dart';

import 'package:omi/backend/http/api/apps.dart' as apps_api;
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/http/api/account_deletion.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/services/account_deletion_data.dart';
import 'package:omi/env/env.dart';
import 'package:omi/env/environment_profile.dart';
import 'package:omi/env/legal_links.dart';
import 'package:omi/app_globals.dart';
import 'package:omi/providers/base_provider.dart';
import 'package:omi/services/account_cutover/account_cutover_runtime.dart';
import 'package:omi/services/auth_service.dart';
import 'package:omi/services/siri_integration.dart';
import 'package:omi/services/auth/auth_token_result.dart';
import 'package:omi/utils/auth/clear_user_state.dart';
import 'package:omi/utils/alerts/app_snackbar.dart';
import 'package:omi/utils/logger.dart';
import 'package:omi/utils/platform/platform_manager.dart';

class AuthenticationProvider extends BaseProvider {
  /// The single principal, resolved fresh from the local identity each read.
  AuthUserSnapshot? get user => AuthService.instance.currentUser;

  String? authToken;
  bool _loading = false;
  bool _requiresReauthentication = false;
  AuthSessionExpirationReason? _sessionExpirationReason;
  int _sessionExpirationGeneration = 0;
  StreamSubscription<int>? _authStateSubscription;
  StreamSubscription<AuthSessionExpiredEvent>? _sessionExpiredSubscription;

  @override
  bool get loading => _loading;
  bool get requiresReauthentication => _requiresReauthentication;

  /// Why the current session expired, while [requiresReauthentication] is true.
  AuthSessionExpirationReason? get sessionExpirationReason => _sessionExpirationReason;
  int get sessionExpirationGeneration => _sessionExpirationGeneration;

  AuthenticationProvider({bool initializeListeners = true}) {
    if (initializeListeners) _initializeAuthListeners();
  }

  static const _pendingDeletionUidsKey = 'pendingDeletionOwnerUids';
  String _startupUid = '';
  String? _deletionStatusUid;
  Future<ApiResult<AccountDeletionStatus>>? _deletionStatus;

  Future<ApiResult<AccountDeletionStatus>> checkAccountDeletion({bool refresh = false}) {
    final uid = user?.uid;
    if (refresh || uid != _deletionStatusUid || _deletionStatus == null) {
      _deletionStatusUid = uid;
      _deletionStatus = _readDeletionStatusForOwner(uid);
    }
    return _deletionStatus!;
  }

  Future<ApiResult<AccountDeletionStatus>> _readDeletionStatusForOwner(String? uid) async {
    if (uid == null || uid.isEmpty) return const ApiFailure(ApiProblem(ApiProblemKind.authTerminal));
    final prefs = SharedPreferencesUtil();
    final result = await readAccountDeletionForSignIn(
      allowCachedOfflineAccount: canUseCachedAccountOffline(
        uid: uid,
        startupUid: _startupUid,
        pendingUid: prefs.getStringList(_pendingDeletionUidsKey).contains(uid) ? uid : '',
        onboardingCompleted: prefs.onboardingCompleted,
      ),
    );
    if (user?.uid != uid) return const ApiFailure(ApiProblem(ApiProblemKind.authTerminal));
    if (result case ApiSuccess<AccountDeletionStatus>(:final data)) {
      final pending = prefs.getStringList(_pendingDeletionUidsKey).toSet();
      final changed = data.pendingDeletion ? pending.add(uid) : pending.remove(uid);
      if (changed) await prefs.saveStringList(_pendingDeletionUidsKey, pending.toList());
    }
    return result;
  }

  void _initializeAuthListeners() {
    _startupUid = SharedPreferencesUtil().uid;
    Logger.debug('DEBUG AuthProvider: Initial currentUser=${user?.uid}');

    Future.microtask(() {
      // The local identity never changes in the 小蜗 build except on an
      // explicit sign-out/sign-in, which bumps the session generation. Bind
      // identity and the Siri projection off that single stream instead of the
      // removed Firebase auth/id-token streams.
      _authStateSubscription = AuthService.instance.sessionGenerationEvents.listen((_) async {
        final snapshot = user;
        PlatformManager.instance.analytics.bindIdentity(snapshot?.uid);
        final cutoverOwner = snapshot == null || snapshot.isAnonymous ? null : snapshot.uid;
        unawaited(AccountCutoverRuntime.instance.bindAuthenticatedOwner(cutoverOwner));
        notifyListeners();
        await SiriIntegration.instance.accountChanged(snapshot);
      });
      _sessionExpiredSubscription = AuthService.instance.sessionExpiredEvents.listen((event) async {
        _requiresReauthentication = true;
        _sessionExpirationReason = event.reason;
        _sessionExpirationGeneration++;
        authToken = null;
        final rootContext = globalNavigatorKey.currentContext;
        if (rootContext != null && rootContext.mounted) {
          clearAllUserState(rootContext);
        }
        notifyListeners();
        await SiriIntegration.instance.accountChanged(null);
      });
    });
  }

  bool isSignedIn() {
    return !_requiresReauthentication && AuthService.instance.isSignedIn();
  }

  @override
  void dispose() {
    _authStateSubscription?.cancel();
    _sessionExpiredSubscription?.cancel();
    super.dispose();
  }

  void setLoading(bool value) {
    _loading = value;
    notifyListeners();
  }

  /// True only for a local_dev build. Drives whether the dev sign-in affordance
  /// is offered at all.
  bool get isLocalDevProfile => Env.profile == AppEnvironmentProfile.localDev;

  /// Local dev has one fixed principal; re-establish it without a login page.
  Future<void> onLocalDevSignIn(Function() onSignIn) async {
    if (loading) return;
    setLoading(true);
    try {
      final principal = await AuthService.instance.signInWithLocalDevToken();
      if (principal != null) {
        authToken = await AuthService.instance.getIdToken();
        _requiresReauthentication = false;
        notifyListeners();
        onSignIn();
      } else {
        AppSnackbar.showSnackbarError('Local development sign-in did not produce a session.');
      }
    } catch (e) {
      Logger.debug('Local development sign in error: $e');
      AppSnackbar.showSnackbarError('$e');
    }
    setLoading(false);
  }

  /// The legal documents this build opens. The 小蜗 build points at this
  /// project's own user agreement and privacy policy; a build that is not the
  /// local fork keeps the upstream documents.
  static String get termsOfServiceUrl => buildLegalDocumentUrls.termsOfService;

  static String get privacyPolicyUrl => buildLegalDocumentUrls.privacyPolicy;

  void openTermsOfService() {
    _launchUrl(termsOfServiceUrl);
  }

  void openPrivacyPolicy() {
    _launchUrl(privacyPolicyUrl);
  }

  void _launchUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) {
      Logger.debug('Invalid URL');
      return;
    }

    await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
  }

  Future<bool> migrateAppOwnerId(String oldId, String sourceToken, AuthSessionSnapshot destination) async {
    return await apps_api.migrateAppOwnerId(oldId, sourceToken, destination: destination);
  }
}
