import 'package:flutter_test/flutter_test.dart';
import 'package:omi/gen/pigeon_communicator.g.dart';
import 'package:omi/services/devices/discovery/native_bluetooth_discoverer.dart';

BlePeripheral _peripheral({required String uuid, required String name}) => BlePeripheral(
      uuid: uuid,
      name: name,
      rssi: -50,
      serviceUuids: const [],
    );

void main() {
  group('scan-time device names', () {
    test('the name the system shows for a paired device wins over the scanned name', () {
      final name = NativeBluetoothDiscoverer.resolveDeviceName(
        _peripheral(uuid: 'AA:BB:CC:DD:EE:FF', name: 'NotePin S'),
        bondedNames: const {'AA:BB:CC:DD:EE:FF': '我的小蜗'},
        persistedNames: const {},
      );

      expect(name, '我的小蜗');
    });

    test('the paired device is found whatever the case of its id', () {
      final name = NativeBluetoothDiscoverer.resolveDeviceName(
        _peripheral(uuid: 'aa:bb:cc:dd:ee:ff', name: ''),
        bondedNames: const {'AA:BB:CC:DD:EE:FF': '我的小蜗'},
        persistedNames: const {},
      );

      expect(name, '我的小蜗');
    });

    test('the scanned name is kept when the device is not paired', () {
      final name = NativeBluetoothDiscoverer.resolveDeviceName(
        _peripheral(uuid: 'AA:BB:CC:DD:EE:FF', name: 'NotePin S'),
        bondedNames: const {},
        persistedNames: const {},
      );

      expect(name, 'NotePin S');
    });

    test('a blank paired-device name does not replace the scanned name', () {
      final name = NativeBluetoothDiscoverer.resolveDeviceName(
        _peripheral(uuid: 'AA:BB:CC:DD:EE:FF', name: 'NotePin S'),
        bondedNames: const {'AA:BB:CC:DD:EE:FF': '   '},
        persistedNames: const {},
      );

      expect(name, 'NotePin S');
    });

    test('the name the device reported over gatt fills an otherwise empty name', () {
      final name = NativeBluetoothDiscoverer.resolveDeviceName(
        _peripheral(uuid: 'AA:BB:CC:DD:EE:FF', name: ''),
        bondedNames: const {},
        persistedNames: const {'AA:BB:CC:DD:EE:FF': '我的小蜗'},
      );

      expect(name, '我的小蜗');
    });

    test('a device nothing is known about stays nameless so the list can label it', () {
      final name = NativeBluetoothDiscoverer.resolveDeviceName(
        _peripheral(uuid: 'AA:BB:CC:DD:EE:FF', name: '  '),
        bondedNames: const {},
        persistedNames: const {},
      );

      expect(name, isEmpty);
    });
  });
}
