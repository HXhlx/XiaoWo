import 'package:flutter/material.dart';
import 'package:flutter_provider_utilities/flutter_provider_utilities.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/providers/base_provider.dart';
import 'package:omi/providers/onboarding_provider.dart';
import 'package:omi/utils/analytics/registry/events.g.dart';

/// A scan provider for widget tests: no devices unless the test says so, no
/// scan, no failure, nothing connected.
///
/// [MessageNotifierMixin] supplies the error/info pair the MessageListener
/// reads; the remaining members are the ones the scan list and the pairing
/// step read.
class StubOnboardingProvider extends BaseProvider with MessageNotifierMixin implements OnboardingProvider {
  StubOnboardingProvider({List<BtDevice> devices = const []}) : deviceList = devices;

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
