import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/services/sockets/on_device_apple_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const batch = MethodChannel('com.omi/on_device');
  const speech = MethodChannel('com.omi.ios/speech');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test('retired overflow readiness uses the standard speech path', () async {
    var batchCalls = 0;
    final speechCalls = <MethodCall>[];
    messenger.setMockMethodCallHandler(batch, (call) async {
      batchCalls++;
      return {'engine': 'parakeet_v2', 'phase': 'installed'};
    });
    messenger.setMockMethodCallHandler(speech, (call) async {
      speechCalls.add(call);
      expect(call.arguments['language'], 'fr');
      return {'engine': 'sfspeech', 'status': 'ready'};
    });
    try {
      final state = await OnDeviceAppleProvider.readiness('fr');
      expect(state.ready, isTrue);
      expect(state.engine, 'sfspeech');
      expect(batchCalls, 0);
      expect(speechCalls, hasLength(1));
    } finally {
      messenger.setMockMethodCallHandler(batch, null);
      messenger.setMockMethodCallHandler(speech, null);
    }
  });
}
