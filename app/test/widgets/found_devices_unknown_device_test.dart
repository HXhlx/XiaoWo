import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/l10n/app_localizations_en.dart';
import 'package:omi/pages/onboarding/find_device/found_devices.dart';
import 'package:omi/providers/device_provider.dart';
import 'package:omi/providers/onboarding_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../integration_test/visual_audit/fakes.dart' show AuditDeviceProvider;
import '../support/onboarding_provider_stub.dart';

Widget host(Widget child) => MaterialApp(
      theme: buildOmiTheme(brightness: Brightness.light),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: const [Locale('en')],
      home: Scaffold(body: child),
    );

BtDevice device(String name, String id) => BtDevice(name: name, id: id, type: DeviceType.omi, rssi: -50);

Future<void> pumpScanList(WidgetTester tester, List<BtDevice> devices) async {
  final provider = StubOnboardingProvider(devices: devices);
  addTearDown(provider.dispose);
  await tester.pumpWidget(host(MultiProvider(
    providers: [
      ChangeNotifierProvider<OnboardingProvider>.value(value: provider),
      ChangeNotifierProvider<DeviceProvider>(create: (_) => AuditDeviceProvider()),
    ],
    child: FoundDevices(goNext: () {}, isFromOnboarding: true),
  )));
  await tester.pump();
}

void main() {
  final l10n = AppLocalizationsEn();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
  });

  testWidgets('a device that advertises no name shows a friendly label, not a bare identifier', (tester) async {
    await pumpScanList(tester, [device('', 'AA:BB:CC:DD:EE:FF')]);

    expect(find.text('${l10n.unknownDevice} (DDEEFF)'), findsOneWidget);
    expect(find.textContaining('AA:BB:CC:DD:EE:FF'), findsNothing);
  });

  testWidgets('a device with a name shows that name', (tester) async {
    await pumpScanList(tester, [device('Omi BEEF', 'AA:BB:CC:DD:EE:FF')]);

    expect(find.text('Omi BEEF'), findsOneWidget);
  });

  testWidgets('two devices with the same name each get their short id', (tester) async {
    await pumpScanList(tester, [
      device('Omi', 'AA:BB:CC:DD:EE:01'),
      device('Omi', 'AA:BB:CC:DD:EE:02'),
    ]);

    expect(find.text('Omi (DDEE01)'), findsOneWidget);
    expect(find.text('Omi (DDEE02)'), findsOneWidget);
  });

  testWidgets('a named device and a nameless one can be told apart', (tester) async {
    await pumpScanList(tester, [
      device('Omi BEEF', 'AA:BB:CC:DD:EE:01'),
      device('', 'AA:BB:CC:DD:EE:02'),
    ]);

    expect(find.text('Omi BEEF'), findsOneWidget);
    expect(find.text('${l10n.unknownDevice} (DDEE02)'), findsOneWidget);
  });
}
