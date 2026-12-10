import 'package:omi/env/local_fork.dart';
import 'package:omi/services/auth_service.dart';

/// LOCAL ADAPT: decide what the local-fork startup sign-in must do with the
/// persisted local principal. The 小蜗 build has a single local identity
/// (`local-dev-user`); upstream's Firebase session is gone with the SDK.
enum LocalForkIdentityAction { reuse, replace, create }

/// Pure decision seam (kept testable without any identity backend).
LocalForkIdentityAction localForkIdentityAction({required bool localFork, required String? currentUid}) {
  if (!localFork) return LocalForkIdentityAction.reuse;
  if (currentUid == null) return LocalForkIdentityAction.create;
  return currentUid == localForkUid ? LocalForkIdentityAction.reuse : LocalForkIdentityAction.replace;
}

/// LOCAL ADAPT: build the invisible local identity the 小蜗 mobile build runs as.
///
/// Returns false instead of throwing so a cold start with the local backend
/// down reaches the onboarding retry screen instead of a login page or crash.
Future<bool> ensureLocalForkSignedIn() async {
  if (!localFork) return false;
  try {
    final current = AuthService.instance.currentUser?.uid;
    switch (localForkIdentityAction(localFork: localFork, currentUid: current)) {
      case LocalForkIdentityAction.reuse:
        return current != null;
      case LocalForkIdentityAction.replace:
        await AuthService.instance.signOut();
        break;
      case LocalForkIdentityAction.create:
        break;
    }
    final principal = await AuthService.instance.signInWithLocalDevToken(uid: localForkUid);
    return principal != null;
  } catch (_) {
    return false;
  }
}
