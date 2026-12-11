sealed class AuthTokenResult {
  const AuthTokenResult();

  String? get tokenOrNull => switch (this) {
        AuthTokenSuccess(:final token) => token,
        _ => null,
      };
}

final class AuthTokenSuccess extends AuthTokenResult {
  const AuthTokenSuccess({required this.token, required this.expirationTime});

  final String token;
  final DateTime? expirationTime;
}

final class AuthTokenTransientFailure extends AuthTokenResult {
  const AuthTokenTransientFailure({required this.failureClass, this.code});

  final String failureClass;
  final String? code;
}

final class AuthTokenMissingUser extends AuthTokenResult {
  const AuthTokenMissingUser();
}

final class AuthTokenMissingToken extends AuthTokenResult {
  const AuthTokenMissingToken();
}

final class AuthTokenTerminalFailure extends AuthTokenResult {
  const AuthTokenTerminalFailure({required this.code});

  final String code;
}

enum AuthSessionExpirationReason {
  missingUser,
  missingToken,
  terminalTokenFailure,
  backendRejectedRefreshedToken,
  accountDeleted,
}

final class AuthSessionExpiredEvent {
  const AuthSessionExpiredEvent({required this.reason, this.code});

  final AuthSessionExpirationReason reason;
  final String? code;
}

final class AuthSessionSnapshot {
  const AuthSessionSnapshot({required this.ownerUid, required this.generation});

  final String ownerUid;
  final int generation;
}

final class AuthUserSnapshot {
  const AuthUserSnapshot({required this.uid, this.email, this.displayName, this.isAnonymous = false});

  final String uid;
  final String? email;
  final String? displayName;

  /// Mirrors Firebase's anonymous-user state so gateway consumers (e.g.
  /// [AuthService.isSignedIn]) keep their exact production semantics when
  /// the gateway is faked at this I/O boundary.
  final bool isAnonymous;
}

final class RefreshedAuthToken {
  const RefreshedAuthToken({required this.token, required this.expirationTime});

  final String? token;
  final DateTime? expirationTime;
}

abstract interface class AuthTokenGateway {
  AuthUserSnapshot? get currentUser;

  Future<RefreshedAuthToken?> forceRefresh();

  Future<void> signOut();
}

/// A refresh failure the identity plane declares terminal (the session can no
/// longer be re-established). Carried by a gateway `forceRefresh` throw so
/// [AuthService] can expire the session without importing any external SDK.
final class AuthTokenTerminalException implements Exception {
  const AuthTokenTerminalException(this.code);

  final String code;

  @override
  String toString() => 'AuthTokenTerminalException($code)';
}

typedef AuthRefreshDelay = Future<void> Function(Duration duration);
typedef AuthTelemetryRecorder = void Function(String eventName, Map<String, dynamic> properties);
typedef AuthTelemetryContextProvider = Map<String, dynamic> Function();
