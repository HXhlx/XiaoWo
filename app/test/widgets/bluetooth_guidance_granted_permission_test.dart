import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/services/devices/bluetooth_readiness.dart';
import 'package:omi/widgets/bluetooth_guidance_listener.dart';

/// After the reader grants Bluetooth in the OS prompt, the guidance published from the earlier
/// check must not pop "Permissions required" again.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const permissionsChannel = MethodChannel('flutter.baseflow.com/permissions/methods');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionsChannel, null);
  });

  testWidgets('an already-granted permission shows no permissions dialog', (tester) async {
    // permission_handler: status 1 = granted for every check.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(permissionsChannel, (
      call,
    ) async {
      if (call.method == 'checkPermissionStatus') return 1;
      if (call.method == 'checkServiceStatus') return 1;
      return null;
    });

    var granted = false;
    // The guidance is published while the permission read says "not granted" (the scan's check),
    // exactly as when the reader answers the OS prompt after the app's own check.
    final readiness = BluetoothReadiness(
      readState: () async => 'on',
      permissionState: (_) async => granted ? null : BluetoothAdapterState.unauthorized,
      observeBridge: false,
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BluetoothGuidanceListener(readiness: readiness, child: const Scaffold(body: SizedBox())),
      ),
    );

    expect(await readiness.ensureReady(BluetoothUse.discovery), isFalse);
    expect(readiness.guidance, isNotNull, reason: 'a guidance is published from the stale check');

    // The reader answered the OS prompt before the listener got to present it.
    granted = true;
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.text('Permissions Required'), findsNothing);
    expect(readiness.guidance, isNull);
  });

  testWidgets('a missing permission still shows the permissions dialog', (tester) async {
    // permission_handler: status 0 = denied for every check.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(permissionsChannel, (
      call,
    ) async {
      if (call.method == 'checkPermissionStatus') return 0;
      if (call.method == 'checkServiceStatus') return 1;
      return null;
    });

    final readiness = BluetoothReadiness(
      readState: () async => 'on',
      permissionState: (_) async => BluetoothAdapterState.unauthorized,
      observeBridge: false,
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BluetoothGuidanceListener(readiness: readiness, child: const Scaffold(body: SizedBox())),
      ),
    );

    expect(await readiness.ensureReady(BluetoothUse.discovery), isFalse);
    await tester.pumpAndSettle();

    expect(find.text('Permissions Required'), findsOneWidget);
    expect(find.text('Open Settings'), findsOneWidget);
  });
}
