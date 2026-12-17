import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';

BtDevice _device(String name, String id) => BtDevice(name: name, id: id, type: DeviceType.omi, rssi: -50);

void main() {
  test('a device that advertises a name shows that name', () {
    final labels = BtDevice.scanListLabels(
      [_device('Omi', 'AA:BB:CC:DD:EE:01')],
      unknownLabel: 'Unknown device',
    );
    expect(labels, ['Omi']);
  });

  test('a device without a name shows a friendly label, not a bare identifier', () {
    final labels = BtDevice.scanListLabels(
      [_device('', 'AA:BB:CC:DD:EE:FF')],
      unknownLabel: 'Unknown device',
    );
    expect(labels.single, startsWith('Unknown device'));
    expect(labels.single, isNot(contains('AA:BB:CC:DD:EE:FF')));
  });

  test('the short suffix is the tail of the identifier, never the whole thing', () {
    final labels = BtDevice.scanListLabels(
      [_device('', 'AA:BB:CC:DD:EE:FF')],
      unknownLabel: 'Unknown device',
    );
    // The tail of a MAC is its NIC part (the vendor sits in the first bytes).
    expect(labels.single, contains('DDEEFF'));
    expect(labels.single, isNot(contains('AA:BB:CC:DD:EE:FF')));
  });

  test('two devices with the same name each get their short id', () {
    final labels = BtDevice.scanListLabels(
      [_device('Omi', 'AA:BB:CC:DD:EE:01'), _device('Omi', 'AA:BB:CC:DD:EE:02')],
      unknownLabel: 'Unknown device',
    );
    expect(labels, hasLength(2));
    expect(labels[0], isNot(labels[1]));
    expect(labels[0], startsWith('Omi'));
    expect(labels[1], startsWith('Omi'));
    expect(labels[0], contains('DDEE01'));
    expect(labels[1], contains('DDEE02'));
  });

  test('a device with a unique name keeps it plain', () {
    final labels = BtDevice.scanListLabels(
      [_device('Omi', 'AA:BB:CC:DD:EE:01'), _device('AirPods', 'AA:BB:CC:DD:EE:02')],
      unknownLabel: 'Unknown device',
    );
    expect(labels, ['Omi', 'AirPods']);
  });
}
