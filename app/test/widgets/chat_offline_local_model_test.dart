/// The composer's offline gate. The local fork with a downloaded on-device
/// model keeps chat usable with no network interface; cloud routes and a
/// missing local model keep the upstream connectivity gate.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:omi/backend/http/api/chat_sessions.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/message.dart';
import 'package:omi/env/env.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/chat/page.dart';
import 'package:omi/providers/app_provider.dart';
import 'package:omi/providers/connectivity_provider.dart';
import 'package:omi/providers/home_provider.dart';
import 'package:omi/providers/integration_provider.dart';
import 'package:omi/providers/message_provider.dart';
import 'package:omi/providers/voice_recorder_provider.dart';
import 'package:omi/utils/platform/platform_manager.dart';

class _OfflineConnectivity extends ConnectivityProvider {
  @override
  bool get isConnected => false;
}

class _QuietMessages extends MessageProvider {
  _QuietMessages(ChatSessionsApi sessions) : super(sessionsApi: sessions);

  @override
  Future<void> fetchChatApps() async {}

  @override
  Future refreshMessages({bool dropdownSelected = false}) async {}
}

Widget _chat({
  required MessageProvider provider,
  required bool localFork,
  required bool localModelReady,
}) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: const [Locale('en')],
    builder: (context, child) =>
        MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
    home: MultiProvider(
      providers: [
        ChangeNotifierProvider<MessageProvider>.value(value: provider),
        ChangeNotifierProvider<ConnectivityProvider>(create: (_) => _OfflineConnectivity()),
        ChangeNotifierProvider(create: (_) => HomeProvider()),
        ChangeNotifierProvider(create: (_) => VoiceRecorderProvider()),
        ChangeNotifierProvider(create: (_) => AppProvider()),
        ChangeNotifierProvider(
          create: (_) => IntegrationProvider(
            fetchStatus: (_) async => null,
            saveStatus: (_, __) async => false,
            deleteStatus: (_) async => false,
            persistPref: (_, __) async {},
          ),
        ),
      ],
      child: ChatPage(
        localForkOverride: localFork,
        localChatModelReadyOverride: localModelReady,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    Env.init(const _EnvFields());
  });

  setUp(() async {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    PlatformManager.initializeForLocalHarness();
  });

  Future<void> pumpChat(
    WidgetTester tester, {
    required bool localFork,
    required bool localModelReady,
    required List<String> sent,
  }) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final provider = _QuietMessages(_Sessions())
      ..chatSessionId = 'offline-session'
      ..replyStreamOverride = (text, {appId, filesId, context, chatSessionId}) async* {
        sent.add(text);
        yield ServerMessageChunk(
          'r1',
          '',
          MessageChunkType.done,
          message: ServerMessage(
            'r1',
            DateTime.utc(2026, 12, 18),
            'Local reply',
            MessageSender.ai,
            MessageType.text,
            null,
            false,
            [],
            [],
            [],
          ),
        );
      };
    addTearDown(provider.dispose);

    await tester.pumpWidget(_chat(
      provider: provider,
      localFork: localFork,
      localModelReady: localModelReady,
    ));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('omi.chat.input')), 'Anybody there?');
    await tester.pump();
  }

  bool sendEnabled(WidgetTester tester) =>
      tester.widget<GestureDetector>(find.byKey(const ValueKey('omi.chat.send'))).onTap != null;

  testWidgets('no interface plus a ready local model can send, with no offline hint', (tester) async {
    final sent = <String>[];
    await pumpChat(tester, localFork: true, localModelReady: true, sent: sent);

    expect(sendEnabled(tester), isTrue);
    expect(find.text("You're offline. Reconnect to send messages."), findsNothing);

    await tester.tap(find.byKey(const ValueKey('omi.chat.send')));
    await tester.pump();
    await tester.pump();
    expect(sent, ['Anybody there?']);
  });

  testWidgets('a cloud route still disables sending with no interface', (tester) async {
    final sent = <String>[];
    await pumpChat(tester, localFork: false, localModelReady: true, sent: sent);

    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
    expect(sent, isEmpty);
  });

  testWidgets('a local fork without a downloaded model still disables sending', (tester) async {
    final sent = <String>[];
    await pumpChat(tester, localFork: true, localModelReady: false, sent: sent);

    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
    expect(sent, isEmpty);
  });
}

class _Sessions extends ChatSessionsApi {
  @override
  Future<ApiResult<List<ServerMessage>>> messages(String id, {int offset = 0, int limit = 100}) async =>
      const ApiSuccess([]);

  @override
  Future<ApiResult<String>> title(String id, List<ServerMessage> messages) async => const ApiSuccess('Title');
}

final class _EnvFields implements EnvFields {
  const _EnvFields();

  @override
  String? get apiBaseUrl => 'http://127.0.0.1:9/';

  @override
  String? get googleClientId => null;

  @override
  String? get googleClientSecret => null;

  @override
  String? get intercomAppId => null;

  @override
  String? get intercomIOSApiKey => null;

  @override
  String? get intercomAndroidApiKey => null;

  @override
  String? get posthogApiKey => null;

  @override
  bool? get useAuthCustomToken => false;

  @override
  bool? get useWebAuth => false;
}
