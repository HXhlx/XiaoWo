import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';

/// Phase-one visual freeze: a fresh install must not enable the chest camera,
/// and the getter must still follow the stored preference rather than a
/// constant. The device-side half (no camera foreground service while
/// recording) is a real-device case, not a hermetic test.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  test('fresh preferences keep the chest camera off', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await SharedPreferencesUtil.init();

    expect(SharedPreferencesUtil().chestCameraEnabled, isFalse);
  });

  test('the getter reads the stored preference', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{'chestCameraEnabled': true});
    await SharedPreferencesUtil.init();

    expect(SharedPreferencesUtil().chestCameraEnabled, isTrue);
  });
}
