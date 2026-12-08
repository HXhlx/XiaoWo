import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/services/accessibility/accessibility_reader_service.dart';
import 'package:omi/services/device_tools/device_tool_surface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.omi/accessibility');
  late List<MethodCall> calls;
  late Object? nextResponse;

  setUp(() {
    calls = [];
    nextResponse = {'ok': true};
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        calls.add(call);
        return nextResponse;
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  // `supported` is injected so the Android and iOS behaviours run identically
  // on a desktop test host and on a real device.
  AccessibilityReaderService androidService() => AccessibilityReaderService(channel: channel, supported: true);
  AccessibilityReaderService unsupportedService() => AccessibilityReaderService(channel: channel, supported: false);

  group('isServiceEnabled', () {
    test('passes the native state through', () async {
      nextResponse = true;
      expect(await androidService().isServiceEnabled(), isTrue);

      nextResponse = false;
      expect(await androidService().isServiceEnabled(), isFalse);
      expect(calls, hasLength(2));
      expect(calls.every((call) => call.method == 'isServiceEnabled'), isTrue);
    });

    test('fails closed to false when the plugin is not registered', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);

      expect(await androidService().isServiceEnabled(), isFalse);
    });

    test('an unsupported platform reports false without touching the channel', () async {
      expect(await unsupportedService().isServiceEnabled(), isFalse);
      expect(calls, isEmpty);
    });
  });

  group('snapshotScreen', () {
    test('returns the native snapshot map and forwards maxNodes', () async {
      nextResponse = {
        'ok': true,
        'package': 'com.example.app',
        'nodes': [
          {'text': 'Hello'},
        ],
      };

      final snapshot = await androidService().snapshotScreen(maxNodes: 120);

      expect(calls.single.method, 'snapshotScreen');
      expect(calls.single.arguments, {'maxNodes': 120});
      expect(snapshot!['ok'], isTrue);
      expect(snapshot['package'], 'com.example.app');
    });

    test('returns the native failure map untouched', () async {
      nextResponse = {'ok': false, 'reason': 'accessibility_disabled', 'error': 'not enabled'};

      final snapshot = await androidService().snapshotScreen();

      expect(snapshot!['ok'], isFalse);
      expect(snapshot['reason'], 'accessibility_disabled');
      expect(snapshot['error'], 'not enabled');
    });

    test('shapes a native error as its code, keeping accessibility_disabled routable', () async {
      // The real plugin signals service-disabled via result.error(code), which
      // arrives here as a PlatformException; the code is the reason vocabulary
      // the tool surface keys on for next_tool routing.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => throw PlatformException(code: 'accessibility_disabled', message: 'not connected'),
      );

      final snapshot = await androidService().snapshotScreen();

      expect(snapshot!['ok'], isFalse);
      expect(snapshot['reason'], 'accessibility_disabled');
      expect(snapshot['error'], 'not connected');
    });

    test('shapes a missing plugin as surface_unavailable', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);

      final snapshot = await androidService().snapshotScreen();

      expect(snapshot!['ok'], isFalse);
      expect(snapshot['reason'], 'surface_unavailable');
    });

    test('an unsupported platform returns null without touching the channel', () async {
      expect(await unsupportedService().snapshotScreen(), isNull);
      expect(calls, isEmpty);
    });
  });

  group('openAccessibilitySettings', () {
    test('invokes the native settings opener', () async {
      final result = await androidService().openAccessibilitySettings();

      expect(result.ok, isTrue);
      expect(calls.single.method, 'openAccessibilitySettings');
    });

    test('shapes a missing plugin as surface_unavailable', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);

      final result = await androidService().openAccessibilitySettings();

      expect(result.ok, isFalse);
      expect(result.reason, 'surface_unavailable');
    });
  });

  group('node actions', () {
    // tapNode and setNodeText stay off the tool surface for now — the
    // snapshot ships read-only first. These pin the wire contract.
    test('tapNode passes the node id', () async {
      final result = await androidService().tapNode(7);

      expect(result.ok, isTrue);
      expect(calls.single.method, 'tapNode');
      expect(calls.single.arguments, {'id': 7});
    });

    test('setNodeText passes the node id and text', () async {
      final result = await androidService().setNodeText(7, 'hello');

      expect(result.ok, isTrue);
      expect(calls.single.method, 'setNodeText');
      expect(calls.single.arguments, {'id': 7, 'text': 'hello'});
    });

    test('globalAction passes the action name through', () async {
      nextResponse = {'ok': true};

      final result = await androidService().globalAction('back');

      expect(result['ok'], isTrue);
      expect(calls.single.method, 'globalAction');
      expect(calls.single.arguments, {'action': 'back'});
    });

    test('an unsupported platform fails closed without touching the channel', () async {
      expect((await unsupportedService().tapNode(1)).reason, 'unsupported_platform');
      expect((await unsupportedService().setNodeText(1, 'x')).reason, 'unsupported_platform');
      expect((await unsupportedService().globalAction('back'))['reason'], 'unsupported_platform');
      expect(calls, isEmpty);
    });
  });

  group('serviceState', () {
    test('yields nothing on an unsupported platform', () async {
      final events = await unsupportedService().serviceState.toList();

      expect(events, isEmpty);
      expect(calls, isEmpty);
    });
  });

  group('on the device tool surface', () {
    test('read_screen execution with the service disabled returns next_tool', () async {
      nextResponse = {'ok': false, 'reason': 'accessibility_disabled', 'error': 'not enabled'};

      final surface = DeviceToolSurface(accessibilityChannel: channel, platform: 'android');
      final result = await surface.execute('read_screen', const {});

      expect(result.ok, isFalse);
      expect(result.reason, 'accessibility_disabled');
      expect(result.payload['next_tool'], DeviceToolSurface.openAccessibilitySettingsTool);
    });

    test('an unknown platform advertises no tools', () async {
      final surface = DeviceToolSurface(channel: const MethodChannel('com.omi.device_tools'), platform: 'windows');

      expect(surface.tools, isEmpty);
      expect(await surface.availableTools(), isEmpty);
      expect(calls, isEmpty);
    });
  });
}
