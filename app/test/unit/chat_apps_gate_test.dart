import 'package:flutter_test/flutter_test.dart';
import 'package:omi/services/experiments/chat_apps_gate.dart';

void main() {
  test('retired public rollout stays off without reading flags or payloads', () async {
    var flagReads = 0;
    var payloadReads = 0;
    final config = await ChatAppsGate.read(
      readFlag: (_) async {
        flagReads++;
        return true;
      },
      readPayload: (_) async {
        payloadReads++;
        return {
          'telegram': {'provider': 'telegram', 'address': 'test_bot'},
          'imessage': {'provider': 'test', 'address': '+10000000000'},
        };
      },
    );
    expect(config, same(ChatAppsConfig.off));
    expect(flagReads, 0);
    expect(payloadReads, 0);
  });

  test('private-channel boundary key remains registered', () {
    expect(ChatAppsGate.allChannelsFlag, 'mobile-chat-apps-all-channels');
  });
}
