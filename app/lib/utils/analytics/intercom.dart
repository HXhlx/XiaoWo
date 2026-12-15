/// Intercom was removed with the external SDKs (owner's 2026-12-09 decision).
///
/// The class is kept as a no-op so the many call sites (`PlatformManager.instance.intercom`,
/// feedback/support rows, onboarding user sync) keep compiling and simply do nothing.
/// [isIntercomEnabled] is always false, which is what hides every chat entry point in the UI
/// instead of leaving a dead button.
class IntercomManager {
  static final IntercomManager _instance = IntercomManager._internal();
  static IntercomManager get instance => _instance;

  IntercomManager._internal();

  factory IntercomManager() {
    return _instance;
  }

  /// Always false: there is no Intercom messenger any more.
  bool get isIntercomEnabled => false;

  /// A no-op stand-in for the removed `Intercom.instance`. Any call that still
  /// reaches it (legacy UI paths) does nothing.
  _NoopIntercom get intercom => _NoopIntercom.instance; // ignore: library_private_types_in_public_api

  Future<void> initIntercom() async {}

  Future displayChargingArticle(String device) async {}

  Future loginIdentifiedUser(String uid) async {}

  Future loginUnidentifiedUser() async {}

  Future displayEarnMoneyArticle() async {}

  Future displayFirmwareUpdateArticle() async {}

  Future logEvent(String eventName, {Map<String, dynamic>? metaData}) async {}

  Future updateCustomAttributes(Map<String, dynamic> attributes) async {}

  Future updateUser(String? email, String? name, String? uid) async {}

  Future<void> setUserAttributes() async {}

  Future<void> sendTokenToIntercom(String token) async {}
}

/// No-op stand-in for the removed Intercom SDK singleton.
class _NoopIntercom {
  static final _NoopIntercom instance = _NoopIntercom._();

  _NoopIntercom._();

  Future<void> displayMessenger() async {}
}
