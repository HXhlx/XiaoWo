import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';

void main() {
  test('shows the device name when the device has one', () {
    final device = BtDevice(name: 'AirPods Pro', id: 'AAAA-0001', type: DeviceType.omi, rssi: -50);
    expect(device.displayName, 'AirPods Pro');
  });

  test('falls back to a shortened identifier when the name is empty', () {
    final device = BtDevice(name: '  ', id: 'AAAA-0001', type: DeviceType.omi, rssi: -50);
    expect(device.displayName, isNotEmpty);
    expect(device.displayName, isNot('AAAA-0001'));
    expect(device.displayName.length, lessThanOrEqualTo(6));
  });
}
