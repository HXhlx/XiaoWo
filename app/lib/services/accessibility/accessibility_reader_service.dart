import 'dart:io';

import 'package:flutter/services.dart';
import 'package:omi/services/device_tools/device_tool_surface.dart';

/// Dart bridge to the Android screen-reading accessibility service.
///
/// The native side is an AccessibilityService the user enables in system
/// settings — Android offers no runtime prompt for it — so every flow here
/// starts from [isServiceEnabled], and the settings screen is one
/// [openAccessibilitySettings] away. Strings travel to the model as tool
/// results, never to the user directly, so none of them go through l10n.
class AccessibilityReaderService {
  static const MethodChannel channel = MethodChannel('com.omi/accessibility');
  static const EventChannel eventChannel = EventChannel('com.omi/accessibility/events');

  static const String _unsupportedError = 'The accessibility reader is only available on Android.';
  static const String _unregisteredError = 'The accessibility reader is not registered in this build.';

  AccessibilityReaderService({MethodChannel? channel, bool? supported})
      // Injectable so the Android behaviour is exercised by tests running on a
      // desktop host, where `Platform.isAndroid` would otherwise skip it.
      : _channel = channel ?? AccessibilityReaderService.channel,
        supported = supported ?? Platform.isAndroid;

  final MethodChannel _channel;

  /// Android is the only mobile platform exposing a readable accessibility
  /// node tree; iOS has no equivalent surface.
  final bool supported;

  Stream<bool>? _stateStream;

  /// Whether the user has enabled the service in system settings.
  Future<bool> isServiceEnabled() async {
    if (!supported) return false;
    try {
      return await _channel.invokeMethod<bool>('isServiceEnabled') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Broadcast stream of the service's on/off state, pushed by the native side
  /// as the user toggles it in system settings. Memoized so repeated listeners
  /// share one native subscription instead of piling up StreamHandlers.
  Stream<bool> get serviceState {
    if (!supported) return const Stream.empty();
    return _stateStream ??= eventChannel.receiveBroadcastStream().map<bool>((event) => event == true);
  }

  /// Opens the system accessibility settings screen. That page is the only
  /// place the service can be enabled, which makes it the confirmation
  /// surface for the `open_accessibility_settings` tool.
  Future<DeviceToolResult> openAccessibilitySettings() => _invoke('openAccessibilitySettings', null);

  /// Reads the active window as a structured node tree: `{ok, nodes, package}`
  /// on success, `{ok: false, reason, error}` on failure. Null means this
  /// platform has no accessibility bridge to ask.
  Future<Map<String, dynamic>?> snapshotScreen({int? maxNodes}) async {
    if (!supported) return null;
    try {
      final raw = await _channel.invokeMethod<dynamic>('snapshotScreen', {
        if (maxNodes != null) 'maxNodes': maxNodes,
      });
      if (raw is Map) return Map<String, dynamic>.from(raw);
      return {'ok': false, 'reason': 'read_failed', 'error': 'The screen snapshot returned no node tree.'};
    } on PlatformException catch (e) {
      // Native error codes (accessibility_disabled, no_active_window, ...) are
      // the reason vocabulary the tool surface keys on, so they pass through
      // rather than being flattened into a generic platform_error.
      return {'ok': false, 'reason': e.code, 'error': e.message ?? e.code};
    } on MissingPluginException {
      return {'ok': false, 'reason': 'surface_unavailable', 'error': _unregisteredError};
    }
  }

  /// Not exposed as a tool yet — the snapshot ships read-only first.
  Future<DeviceToolResult> tapNode(int id) => _invoke('tapNode', {'id': id});

  /// Not exposed as a tool yet — the snapshot ships read-only first.
  Future<DeviceToolResult> setNodeText(int id, String text) => _invoke('setNodeText', {'id': id, 'text': text});

  /// Runs a global accessibility action by name (`back`, `home`, ...).
  Future<Map<String, dynamic>> globalAction(String name) async {
    if (!supported) return {'ok': false, 'reason': 'unsupported_platform', 'error': _unsupportedError};
    try {
      final raw = await _channel.invokeMethod<dynamic>('globalAction', {'action': name});
      if (raw is Map) return Map<String, dynamic>.from(raw);
      return {'ok': true, 'value': raw};
    } on PlatformException catch (e) {
      return {'ok': false, 'reason': e.code, 'error': e.message ?? e.code};
    } on MissingPluginException {
      return {'ok': false, 'reason': 'surface_unavailable', 'error': _unregisteredError};
    }
  }

  Future<DeviceToolResult> _invoke(String method, Map<String, dynamic>? arguments) async {
    if (!supported) return DeviceToolResult.failure('unsupported_platform', _unsupportedError);
    try {
      final raw = await _channel.invokeMethod<dynamic>(method, arguments);
      if (raw is Map) return DeviceToolResult(Map<String, dynamic>.from(raw));
      return DeviceToolResult({'ok': true, 'value': raw});
    } on PlatformException catch (e) {
      return DeviceToolResult.failure(e.code, e.message ?? e.code);
    } on MissingPluginException {
      return DeviceToolResult.failure('surface_unavailable', _unregisteredError);
    }
  }
}
