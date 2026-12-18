/// The composer's offline gate. The local fork keeps chat usable only while
/// the resolved llm route is local-llm, its model is downloaded, and the
/// question carries no attachment. Every other case keeps the upstream
/// connectivity gate.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:omi/backend/http/api/chat_sessions.dart';
import 'package:omi/backend/http/api/provider_settings.dart';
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
  required Future<bool> Function()? eligible,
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
        localForkOverride: true,
        offlineChatEligibleOverride: eligible,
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
    Future<bool> Function()? eligible,
    bool withAttachment = false,
  }) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final provider = _QuietMessages(_Sessions())
      ..chatSessionId = 'offline-session'
      ..replyStreamOverride = (text, {appId, filesId, context, chatSessionId}) async* {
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
    if (withAttachment) {
      provider.selectedFiles.add(File('/tmp/xw-offline-attachment.png'));
      provider.selectedFileTypes.add('image');
    }

    await tester.pumpWidget(_chat(provider: provider, eligible: eligible));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('omi.chat.input')), 'Anybody there?');
    await tester.pump();
  }

  bool sendEnabled(WidgetTester tester) =>
      tester.widget<GestureDetector>(find.byKey(const ValueKey('omi.chat.send'))).onTap != null;

  testWidgets('local route with a downloaded model sends offline, no offline hint', (tester) async {
    await pumpChat(tester, eligible: () async => true);

    expect(sendEnabled(tester), isTrue);
    expect(find.text("You're offline. Reconnect to send messages."), findsNothing);
  });

  testWidgets('a downloaded model is not enough when the route is cloud', (tester) async {
    await pumpChat(tester, eligible: () async => false);

    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
  });

  testWidgets('a kept-alive page re-resolves cloud to local and back on provider changes', (tester) async {
    var eligible = false;
    await pumpChat(tester, eligible: () async => eligible);
    expect(sendEnabled(tester), isFalse);

    eligible = true;
    ProviderApi.revisions.value++;
    await tester.pumpAndSettle();
    expect(sendEnabled(tester), isTrue);
    expect(find.text("You're offline. Reconnect to send messages."), findsNothing);

    eligible = false;
    ProviderApi.revisions.value++;
    await tester.pumpAndSettle();
    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
  });

  testWidgets('an attachment keeps the upstream gate even with a ready local model', (tester) async {
    await pumpChat(tester, eligible: () async => true, withAttachment: true);

    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
  });

  testWidgets('a stale probe result cannot overwrite a newer route decision', (tester) async {
    final oldest = Completer<bool>();
    var calls = 0;
    Future<bool> eligible() {
      calls++;
      return calls == 1 ? oldest.future : Future.value(false);
    }

    await pumpChat(tester, eligible: eligible);
    // Probe 1 is still in flight; the page keeps the fail-closed default.
    expect(sendEnabled(tester), isFalse);

    ProviderApi.revisions.value++;
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(sendEnabled(tester), isFalse);

    // The older probe now lands with true, but its revision is stale.
    oldest.complete(true);
    await tester.pumpAndSettle();
    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
  });

  testWidgets('unreadable provider settings fail closed without a test override', (tester) async {
    // No override: the real resolver runs and the hermetic test HTTP layer
    // answers 400, so both settings reads fail and the gate stays up.
    await pumpChat(tester);

    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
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
