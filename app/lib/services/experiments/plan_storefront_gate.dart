/// Client presentation gates only. Backend visibility and entitlement decisions win.
/// Both rollouts were retired at their default-off behavior.
abstract final class PlanStorefrontGate {
  static Future<bool> sheetEnabled({Future<bool> Function(String)? readFlag}) async => false;
  static Future<bool> upsellsEnabled({Future<bool> Function(String)? readFlag}) async => false;
  static Future<bool> contextualEnabled({Future<bool> Function(String)? readFlag}) async => false;
}
