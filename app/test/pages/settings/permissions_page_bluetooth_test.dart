import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/l10n/app_localizations_en.dart';
import 'package:omi/pages/settings/permissions_page.dart';
import 'package:omi/ui/omi_theme.dart';
import 'package:omi/utils/analytics/analytics_adapter.dart';
import 'package:omi/utils/analytics/analytics_manager.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingAdapter implements AnalyticsAdapter {
  final events = <(String, Map<String, Object>)>[];

  @override
  bool isInitialized = false;

  @override
  Future<void> init() async => isInitialized = true;

  @override
  void track({required String eventName, Map<String, Object>? properties}) {
    events.add((eventName, properties ?? const {}));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

Widget _app() => MaterialApp(
      theme: buildOmiTheme(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: const [Locale('en')],
      home: const PermissionsPage(),
    );

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const permissions = MethodChannel('flutter.baseflow.com/permissions/methods');
  // permission_handler_android values for BLUETOOTH_SCAN and BLUETOOTH_CONNECT.
  const bluetoothScan = 28;
  const bluetoothConnect = 30;
  final l10n = AppLocalizationsEn();
  late _RecordingAdapter adapter;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    AnalyticsManager.resetForTesting();
    PackageInfo.setMockInitialValues(
      appName: 'Omi Test',
      packageName: 'com.omi.test',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    adapter = _RecordingAdapter();
    AnalyticsManager.configure(adapter);
    await AnalyticsManager.init();
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(permissions, null);
    AnalyticsManager.resetForTesting();
  });

  Future<void> exerciseBluetoothTap(
    WidgetTester tester, {
    required Map<int, int> reply,
    required bool expectEnabled,
    required bool expectSettings,
    required bool grantedAfter,
  }) async {
    var granted = false;
    var openSettingsCalls = 0;
    var checkCount = 0;
    final requestBatches = <List<int>>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(permissions, (call) async {
      if (call.method == 'checkPermissionStatus') {
        checkCount++;
        final permission = call.arguments as int;
        if (permission == bluetoothScan || permission == bluetoothConnect) return granted ? 1 : 0;
        return 0;
      }
      if (call.method == 'requestPermissions') {
        final batch = (call.arguments as List).cast<int>().toList();
        requestBatches.add(batch);
        granted = reply.values.every((status) => status == 1);
        return {for (final permission in batch) permission: reply[permission] ?? 0};
      }
      if (call.method == 'openAppSettings') {
        openSettingsCalls++;
        return true;
      }
      return 0;
    });

    await tester.pumpWidget(_app());
    await tester.pumpAndSettle();
    expect(find.text(l10n.bluetooth), findsOneWidget);
    expect(find.text(l10n.permissionEnable), findsWidgets);

    await tester.ensureVisible(find.text(l10n.bluetooth));
    await tester.tap(find.text(l10n.bluetooth));
    await tester.pumpAndSettle();

    expect(requestBatches, hasLength(1));
    expect(requestBatches.single, unorderedEquals([bluetoothScan, bluetoothConnect]));
    expect(openSettingsCalls, expectSettings ? 1 : 0);
    if (expectEnabled) {
      expect(find.text(l10n.permissionEnabled), findsOneWidget);
    } else {
      expect(find.text(l10n.permissionEnabled), findsNothing);
    }
    await AnalyticsManager.flushPending(force: true);
    final changed = adapter.events.where((event) => event.$1 == 'Permission Changed').toList();
    expect(changed, hasLength(1));
    expect(changed.single.$2, containsPair('permission', 'bluetooth'));
    expect(changed.single.$2, containsPair('granted', grantedAfter));

    final checksBefore = checkCount;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(checkCount, greaterThan(checksBefore));
    expect(requestBatches, hasLength(1));
  }

  for (final scenario in [
    (
      name: 'Bluetooth row requests scan and connect together once, then resumes without prompting',
      reply: {bluetoothScan: 1, bluetoothConnect: 1},
      expectEnabled: true,
      expectSettings: false,
      grantedAfter: true,
    ),
    (
      name: 'Bluetooth row opens settings when the batched request is permanently denied',
      reply: {bluetoothScan: 4, bluetoothConnect: 1},
      expectEnabled: false,
      expectSettings: true,
      grantedAfter: false,
    ),
  ]) {
    testWidgets(scenario.name, (tester) async {
      await exerciseBluetoothTap(
        tester,
        reply: scenario.reply,
        expectEnabled: scenario.expectEnabled,
        expectSettings: scenario.expectSettings,
        grantedAfter: scenario.grantedAfter,
      );
    });
  }
}
