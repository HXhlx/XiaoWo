import 'package:flutter/material.dart';
import 'package:flutter_provider_utilities/flutter_provider_utilities.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/onboarding/variants/pocket/pocket_pairing_step.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:omi/providers/home_provider.dart';
import 'package:omi/providers/base_provider.dart';
import 'package:omi/providers/onboarding_provider.dart';
import 'package:omi/utils/analytics/registry/events.g.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../integration_test/visual_audit/fakes.dart' show AuditDeviceProvider;

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  testWidgets('the instructions and the nearby list are one page', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    // The page that used to come before the list now sits on it: one page
    // says how to wake the device and finds it.
    expect(find.byKey(const Key('pairing_wake_instructions')), findsOneWidget);
    expect(find.byKey(const Key('pairing_wake_step_1')), findsOneWidget);
    expect(find.byKey(const Key('pairing_wake_step_3')), findsOneWidget);
    expect(find.byKey(const Key('find_devices_not_now')), findsOneWidget);
  });

  testWidgets('the connection guide stays reachable', (tester) async {
    await tester.pumpWidget(_app());
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.byKey(const Key('pairing_connection_guide_button')), findsOneWidget);
  });

  testWidgets('the device list shows the advertised name and a friendly unknown label', (tester) async {
    await tester.pumpWidget(_app(devices: [
      BtDevice(name: 'S8503', id: 'AA:BB:CC:DD:EE:01', type: DeviceType.omi, rssi: -50),
      BtDevice(name: '', id: 'AA:BB:CC:DD:EE:FF', type: DeviceType.omi, rssi: -50),
    ]));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    expect(find.text('S8503'), findsOneWidget);
    // The device that advertises no name is not a bare identifier any more.
    expect(find.textContaining('Unknown'), findsOneWidget);
    expect(find.text('DDEEFF'), findsNothing);
  });
}

Widget _app({List<BtDevice> devices = const []}) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MultiProvider(
        providers: [
          ChangeNotifierProvider<DeviceProvider>(create: (_) => AuditDeviceProvider()),
          ChangeNotifierProvider<OnboardingProvider>(create: (_) => _StubOnboardingProvider(devices)),
          ChangeNotifierProvider<HomeProvider>(create: (_) => _StubHomeProvider()),
        ],
        child: const PocketPairingStep(onDone: _ignore),
      ),
    );

void _ignore(bool connected) {}

class _StubHomeProvider extends HomeProvider {
  @override
  Future<void> setupHasSpeakerProfile() async {}
}

class _StubOnboardingProvider extends BaseProvider with MessageNotifierMixin implements OnboardingProvider {
  _StubOnboardingProvider(this.deviceList);

  @override
  List<BtDevice> deviceList;

  @override
  List<BtDevice> get visibleDeviceList => deviceList;

  @override
  int get nearbyDeviceCount => deviceList.length;

  @override
  bool isConnected = false;

  @override
  bool isClicked = false;

  @override
  bool enableInstructions = false;

  @override
  bool get isSettlingConnection => false;

  @override
  String deviceName = '';

  @override
  String deviceId = '';

  @override
  int batteryPercentage = -1;

  @override
  DeviceType? deviceType;

  @override
  DeviceConnectFailureShownFailureReason? pairingFailureReason;

  @override
  int pairingFailureVersion = 0;

  @override
  bool get pairingBlockNeedsSettings => false;

  @override
  String? connectingToDeviceId;

  @override
  bool isSavedDevice(BtDevice device) => false;

  @override
  void dismissPairingFailure() {}

  @override
  Future<void> scanDevices({required VoidCallback onShowDialog, VoidCallback? onShowLocationDialog}) async {}

  @override
  void cancelActiveScan() {}

  @override
  Future<bool> recheckPermissionBlock() async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
