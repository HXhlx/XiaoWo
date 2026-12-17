import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/services/bridges/ble_bridge.dart';
import 'package:omi/services/devices/bluetooth_readiness.dart';
import 'package:omi/services/devices/discovery/device_locator.dart';
import 'package:omi/services/devices/models.dart';
import 'package:omi/utils/analytics/registry/events.g.dart';
import 'package:omi/utils/logger.dart';
import 'device_discoverer.dart';

/// BLE discoverer backed by native platform APIs via Pigeon.
/// iOS: CoreBluetooth. Android: BluetoothLeScanner + CompanionDeviceManager.
class NativeBluetoothDiscoverer extends DeviceDiscoverer {
  final BleHostApi _hostApi = BleHostApi();
  Timer? _timeoutTimer;
  Completer<void>? _scanCompleter;

  /// Increments when a scan starts, so a diagnosis can ignore scans from before it was armed.
  static int scanSequence = 0;

  /// How long the scan waits for the platform's known device names before it goes
  /// on without them. The platform already names the peripherals it discovers, so
  /// these names only add what the platform could not read itself.
  static const Duration _knownNamesTimeout = Duration(seconds: 2);

  /// Outcome of the latest scan; distinct advertisers are counted only once it completes.
  static ({DeviceScanEmptyDiagnosisScanOutcome outcome, int peripheralsSeen}) lastScan =
      (outcome: DeviceScanEmptyDiagnosisScanOutcome.notStarted, peripheralsSeen: 0);

  /// Marks the start of a diagnosis window; a scan already in flight belongs to it.
  static ({int sequence, bool inFlight}) markScanWindow() =>
      (sequence: scanSequence, inFlight: lastScan.outcome == DeviceScanEmptyDiagnosisScanOutcome.unfinished);

  /// The latest scan in the window, or not_started when only scans finished before it exist.
  static ({DeviceScanEmptyDiagnosisScanOutcome outcome, int peripheralsSeen}) scanSince(
          ({int sequence, bool inFlight}) mark) =>
      scanSequence != mark.sequence || mark.inFlight
          ? lastScan
          : (outcome: DeviceScanEmptyDiagnosisScanOutcome.notStarted, peripheralsSeen: 0);

  @override
  String get name => 'NativeBluetooth';

  @override
  bool get isSupported => true;

  @override
  Future<DeviceDiscoveryResult> discover({int timeout = 5}) async {
    scanSequence++;
    lastScan = (outcome: DeviceScanEmptyDiagnosisScanOutcome.unfinished, peripheralsSeen: 0);
    if (!await BluetoothReadiness.instance.ensureReady(BluetoothUse.discovery)) {
      lastScan = (outcome: DeviceScanEmptyDiagnosisScanOutcome.blocked, peripheralsSeen: 0);
      return const DeviceDiscoveryResult(devices: [], isBlocked: true);
    }
    final List<BlePeripheral> results = [];
    final heard = <String>{}; // Every advertiser, named or not, for the empty-scan diagnosis.
    final completer = Completer<void>();
    _scanCompleter = completer;

    final previousCallback = BleBridge.instance.peripheralDiscoveredCallback;

    // The names the platform already knows, read before the scan starts so the very
    // first advertisement is named with them too.
    final knownNames = await _knownDeviceNames();

    BleBridge.instance.peripheralDiscoveredCallback = (BlePeripheral peripheral) {
      heard.add(peripheral.uuid);
      final name = resolveDeviceName(
        peripheral,
        bondedNames: knownNames.bonded,
        persistedNames: knownNames.persisted,
      );
      if (name.isNotEmpty) {
        // Deduplicate by UUID
        results.removeWhere((p) => p.uuid == peripheral.uuid);
        results.add(BlePeripheral(
          uuid: peripheral.uuid,
          name: name,
          rssi: peripheral.rssi,
          serviceUuids: peripheral.serviceUuids,
        ));
      }
    };

    try {
      await _hostApi.startScan(timeout, []);

      _timeoutTimer?.cancel();
      _timeoutTimer = Timer(Duration(seconds: timeout), () {
        if (!completer.isCompleted) completer.complete();
      });
      await completer.future;

      _hostApi.stopScan();

      final devices = results.where(_isSupportedPeripheral).map(_peripheralToDevice).toList()
        ..sort((a, b) => b.rssi.compareTo(a.rssi));

      lastScan = (outcome: DeviceScanEmptyDiagnosisScanOutcome.completed, peripheralsSeen: heard.length);
      return DeviceDiscoveryResult(devices: devices);
    } catch (_) {
      lastScan = (outcome: DeviceScanEmptyDiagnosisScanOutcome.failed, peripheralsSeen: 0);
      rethrow;
    } finally {
      _timeoutTimer?.cancel();
      _timeoutTimer = null;
      if (identical(_scanCompleter, completer)) {
        _scanCompleter = null;
      }
      BleBridge.instance.peripheralDiscoveredCallback = previousCallback;
    }
  }

  /// The names the platform already knows, fetched once per scan.
  ///
  /// Both queries are best effort: a platform that cannot answer (no permission, no
  /// paired devices) yields empty maps, and the scan keeps the names the
  /// advertisement carries. They are asked for side by side, so the scan waits for
  /// one timeout instead of two, and one failing query does not cost the other.
  Future<({Map<String, String> bonded, Map<String, String> persisted})> _knownDeviceNames() async {
    final bonded = _knownNames(_hostApi.getBondedDeviceNames(), 'paired');
    final persisted = _knownNames(_hostApi.getPersistedDeviceNames(), 'persisted');
    return (bonded: await bonded, persisted: await persisted);
  }

  /// One best-effort name query. A platform that cannot answer yields no names.
  Future<Map<String, String>> _knownNames(Future<Map<String, String>> query, String source) async {
    try {
      return await query.timeout(_knownNamesTimeout);
    } catch (e) {
      Logger.debug('NativeBluetoothDiscoverer: $source device names unavailable: $e');
      return const <String, String>{};
    }
  }

  /// The name to show for a discovered peripheral.
  ///
  /// The name the OS shows for a device it is paired with wins: that is the alias the
  /// user set in the system Bluetooth settings, so it is the name the user recognises.
  /// The scanned name is the platform-resolved one (advertised > cached > the name the
  /// device reported over GATT > the manufacturer fallback), so it is kept as it is.
  /// Only a device nothing is known about falls back to the name it reported about
  /// itself, and to no name at all when even that is missing.
  @visibleForTesting
  static String resolveDeviceName(
    BlePeripheral peripheral, {
    required Map<String, String> bondedNames,
    required Map<String, String> persistedNames,
  }) {
    final id = peripheral.uuid.toUpperCase();
    final bonded = bondedNames[id]?.trim() ?? '';
    if (bonded.isNotEmpty) return bonded;
    final scanned = peripheral.name.trim();
    if (scanned.isNotEmpty) return scanned;
    return persistedNames[id]?.trim() ?? '';
  }

  @override
  Future<void> stop() async {
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    final completer = _scanCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
    try {
      await _hostApi.stopScan();
    } catch (e) {
      Logger.debug('NativeBluetoothDiscoverer: stop scan error: $e');
    }
  }

  // MARK: - Device type detection (mirrors BtDevice.isSupportedDevice without ScanResult)

  @visibleForTesting
  static bool isSupportedPeripheral(BlePeripheral p) => _isSupportedPeripheral(p);

  @visibleForTesting
  static bool isPlaud(BlePeripheral p) => _isPlaud(p);

  @visibleForTesting
  static BtDevice peripheralToDevice(BlePeripheral p) => _peripheralToDevice(p);

  static bool _isSupportedPeripheral(BlePeripheral p) {
    return _isBee(p) || _isPlaud(p) || _isFieldy(p) || _isFriendPendant(p) || _isLimitless(p) || _isOmi(p);
  }

  static bool _isBee(BlePeripheral p) {
    return p.name.toLowerCase().contains('bee');
  }

  static bool _isPlaud(BlePeripheral p) {
    final name = p.name.toLowerCase();
    return name.startsWith('plaud') || name.contains('notepin') || _hasService(p, plaudServiceUuid);
  }

  static bool _isFieldy(BlePeripheral p) {
    final name = p.name.toLowerCase();
    return name == 'compass' || name == 'fieldy' || _hasService(p, fieldyServiceUuid);
  }

  static bool _isFriendPendant(BlePeripheral p) {
    return p.name.toLowerCase().startsWith('friend_') || _hasService(p, friendPendantServiceUuid);
  }

  static bool _isLimitless(BlePeripheral p) {
    final name = p.name.toLowerCase();
    return name.contains('limitless') || name.contains('pendant') || _hasService(p, limitlessServiceUuid);
  }

  static bool _isOmi(BlePeripheral p) {
    return _hasService(p, omiServiceUuid);
  }

  static bool _hasService(BlePeripheral p, String serviceUuid) {
    final target = serviceUuid.toLowerCase();
    return p.serviceUuids.any((uuid) => uuid.toLowerCase() == target);
  }

  static BtDevice _peripheralToDevice(BlePeripheral p) {
    DeviceType type;
    // The 小蜗 service identifies the device even when the name contains
    // another brand (for example, the short hardware ID in "Omi BEEF").
    if (_isOmi(p)) {
      type = DeviceType.omi;
    } else if (_isBee(p)) {
      type = DeviceType.bee;
    } else if (_isPlaud(p)) {
      type = DeviceType.plaud;
    } else if (_isFieldy(p)) {
      type = DeviceType.fieldy;
    } else if (_isFriendPendant(p)) {
      type = DeviceType.friendPendant;
    } else if (_isLimitless(p)) {
      type = DeviceType.limitless;
    } else {
      type = DeviceType.omi;
    }

    return BtDevice(
      name: p.name,
      id: p.uuid,
      type: type,
      rssi: p.rssi,
      locator: DeviceLocator.bluetooth(deviceId: p.uuid),
    );
  }
}
