/// The local fork chat keeps its single conversation and Clear Chat, without
/// fetching or rendering third-party chat apps, while upstream stays untouched.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:omi/backend/http/api/chat_sessions.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/app.dart';
import 'package:omi/backend/schema/message.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/apps/app_detail/app_detail.dart';
import 'package:omi/pages/chat/page.dart';
import 'package:omi/pages/chat/widgets/chat_apps_drawer.dart';
import 'package:omi/pages/home/home_deep_links.dart';
import 'package:omi/providers/app_provider.dart';
import 'package:omi/providers/connectivity_provider.dart';
import 'package:omi/providers/home_provider.dart';
import 'package:omi/providers/integration_provider.dart';
import 'package:omi/providers/message_provider.dart';
import 'package:omi/providers/voice_recorder_provider.dart';
import 'package:omi/utils/platform/platform_manager.dart';

class _Sessions extends ChatSessionsApi {
  @override
  Future<ApiResult<List<ServerMessage>>> messages(String id, {int offset = 0, int limit = 100}) async =>
      const ApiSuccess([]);

  @override
  Future<ApiResult<String>> title(String id, List<ServerMessage> messages) async => const ApiSuccess('Title');
}

class _OnlineConnectivity extends ConnectivityProvider {
  @override
  bool get isConnected => true;
}

class _OfflineConnectivity extends ConnectivityProvider {
  @override
  bool get isConnected => false;
}

class _CountingMessages extends MessageProvider {
  _CountingMessages() : super(sessionsApi: _Sessions());

  int fetchChatAppsCalls = 0;
  int refreshCalls = 0;
  int clearChatCalls = 0;
  int sendInitialCalls = 0;
  App? initialApp;

  @override
  Future<void> fetchChatApps() async {
    fetchChatAppsCalls++;
  }

  @override
  Future<void> refreshMessages({bool dropdownSelected = false}) async {
    refreshCalls++;
  }

  @override
  Future<void> clearChat() async {
    clearChatCalls++;
    messages = [];
    resetChatDraft();
    notifyListeners();
  }

  @override
  Future<void> sendInitialAppMessage(App? app) async {
    sendInitialCalls++;
    initialApp = app;
  }
}

class _CountingApps extends AppProvider {
  int lookupCalls = 0;
  String? lookedUpId;
  bool lookupFindsApp = true;

  @override
  Future<App?> getAppFromId(String id) async {
    lookupCalls++;
    lookedUpId = id;
    return lookupFindsApp ? _chatApp(id, 'Legacy App') : null;
  }
}

App _chatApp(String id, String name) => App(
      id: id,
      name: name,
      author: 'Omi',
      description: '',
      image: '',
      capabilities: {'chat'},
      status: 'approved',
      category: 'productivity',
      approved: true,
      ratingCount: 0,
      enabled: true,
      deleted: false,
      isPaid: false,
      isUserPaid: false,
    );

ServerMessage _localMessage(String text) => ServerMessage(
      'local-1',
      DateTime.utc(2026, 12, 19),
      text,
      MessageSender.human,
      MessageType.text,
      null,
      false,
      [],
      [],
      [],
    );

Widget _chatHost({
  required MessageProvider provider,
  required AppProvider appProvider,
  required bool connected,
  required bool localFork,
  Future<bool> Function()? eligible,
  String? initialDraft,
}) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: const [Locale('en')],
    builder: (context, child) =>
        MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
    home: MultiProvider(
      providers: [
        ChangeNotifierProvider<MessageProvider>.value(value: provider),
        ChangeNotifierProvider<AppProvider>.value(value: appProvider),
        ChangeNotifierProvider<ConnectivityProvider>(
          create: (_) => connected ? _OnlineConnectivity() : _OfflineConnectivity(),
        ),
        ChangeNotifierProvider(create: (_) => HomeProvider()),
        ChangeNotifierProvider(create: (_) => VoiceRecorderProvider()),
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
        offlineChatEligibleOverride: eligible ?? () async => false,
        initialDraft: initialDraft,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    PlatformManager.initializeForLocalHarness();
  });

  Future<void> pumpChat(
    WidgetTester tester, {
    required _CountingMessages provider,
    required _CountingApps appProvider,
    bool connected = true,
    bool localFork = true,
    Future<bool> Function()? eligible,
    String? initialDraft,
  }) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    provider.updateAppProvider(appProvider);
    await tester.pumpWidget(_chatHost(
      provider: provider,
      appProvider: appProvider,
      connected: connected,
      localFork: localFork,
      eligible: eligible,
      initialDraft: initialDraft,
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('local fork chat skips chat-app requests and third-party entries, keeping draft and history',
      (tester) async {
    final provider = _CountingMessages()..chatSessionId = 'local-session';
    final appProvider = _CountingApps()..selectedChatAppId = 'legacy-selected';
    addTearDown(provider.dispose);
    addTearDown(appProvider.dispose);
    provider
      ..addMessage(_localMessage('Existing local history'))
      ..chatApps = [_chatApp('legacy-selected', 'External Chat')];

    await pumpChat(tester, provider: provider, appProvider: appProvider, initialDraft: 'Keep this draft');

    expect(provider.fetchChatAppsCalls, 0);
    expect(appProvider.selectedChatAppId, '');
    expect(find.byKey(const ValueKey('chat_app_chip')), findsNothing);
    expect(find.byType(ChatAppsDrawer), findsNothing);
    expect(find.text('External Chat'), findsNothing);
    expect(find.text('Enable Apps'), findsNothing);
    expect(find.text('Existing local history'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const ValueKey('omi.chat.input'))).controller!.text, 'Keep this draft');
    expect(find.byKey(const Key('chat_clear')), findsOneWidget);

    await tester.dragFrom(const Offset(395, 300), const Offset(-320, 0));
    await tester.pumpAndSettle();
    expect(find.text('Enable Apps'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('local fork header Clear Chat is accessible and cancels or confirms through the dialog', (tester) async {
    final provider = _CountingMessages()..chatSessionId = 'local-session';
    final appProvider = _CountingApps();
    addTearDown(provider.dispose);
    addTearDown(appProvider.dispose);
    provider.addMessage(_localMessage('Keep until confirmed'));

    await pumpChat(tester, provider: provider, appProvider: appProvider);

    final semantics = tester.ensureSemantics();
    expect(find.bySemanticsLabel('Clear Chat'), findsOneWidget);
    semantics.dispose();

    await tester.tap(find.byKey(const Key('chat_clear')));
    await tester.pumpAndSettle();
    expect(find.text('Clear Chat?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(provider.clearChatCalls, 0);
    expect(provider.messages, isNotEmpty);

    await tester.tap(find.byKey(const Key('chat_clear')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear Chat'));
    await tester.pumpAndSettle();
    expect(provider.clearChatCalls, 1);
    expect(provider.messages, isEmpty);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('local fork header Clear Chat stays blocked while a reply is in progress', (tester) async {
    final provider = _CountingMessages()..chatSessionId = 'local-session';
    final appProvider = _CountingApps();
    addTearDown(provider.dispose);
    addTearDown(appProvider.dispose);
    provider
      ..addMessage(_localMessage('Busy history'))
      ..setSendingMessage(true);

    await pumpChat(tester, provider: provider, appProvider: appProvider);
    expect(provider.canSwitchChat, isFalse);

    await tester.tap(find.byKey(const Key('chat_clear')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Clear Chat?'), findsNothing);
    expect(find.text('Wait for 小蜗 to finish.'), findsOneWidget);
    expect(provider.clearChatCalls, 0);
    expect(provider.messages, isNotEmpty);

    provider.setSendingMessage(false);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('local fork offline plain-text send still works with no third-party app', (tester) async {
    final provider = _CountingMessages()
      ..chatSessionId = 'local-session'
      ..replyStreamOverride = (text, {appId, filesId, context, chatSessionId}) async* {
        yield ServerMessageChunk(
          'local-reply',
          '',
          MessageChunkType.done,
          message: ServerMessage(
            'local-reply',
            DateTime.utc(2026, 12, 19),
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
    final appProvider = _CountingApps()..selectedChatAppId = 'legacy-selected';
    addTearDown(provider.dispose);
    addTearDown(appProvider.dispose);

    await pumpChat(
      tester,
      provider: provider,
      appProvider: appProvider,
      connected: false,
      eligible: () async => true,
    );
    expect(provider.fetchChatAppsCalls, 0);
    expect(appProvider.selectedChatAppId, '');

    await tester.enterText(find.byKey(const ValueKey('omi.chat.input')), 'Offline question');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('omi.chat.send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    final sent = provider.messages.firstWhere((message) => message.text == 'Offline question');
    expect(sent.appId, '');
    expect(provider.messages.any((message) => message.text == 'Local reply'), isTrue);
    expect(provider.fetchChatAppsCalls, 0);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('upstream chat still fetches chat apps and opens the app drawer', (tester) async {
    final provider = _CountingMessages()..chatSessionId = 'upstream-session';
    final appProvider = _CountingApps();
    addTearDown(provider.dispose);
    addTearDown(appProvider.dispose);

    await pumpChat(tester, provider: provider, appProvider: appProvider, localFork: false);

    expect(provider.fetchChatAppsCalls, 1);
    expect(find.byKey(const ValueKey('chat_app_chip')), findsOneWidget);
    expect(find.byKey(const Key('chat_clear')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('chat_app_chip')));
    await tester.pumpAndSettle();
    expect(find.text('Enable Apps'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
  });

  Future<({_CountingMessages messages, _CountingApps apps})> pumpDeepLinkHost(
    WidgetTester tester, {
    String selectedChatAppId = '',
  }) async {
    final messages = _CountingMessages()..chatSessionId = 'deep-link-session';
    final apps = _CountingApps()..selectedChatAppId = selectedChatAppId;
    addTearDown(messages.dispose);
    addTearDown(apps.dispose);
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<MessageProvider>.value(value: messages),
        ChangeNotifierProvider<AppProvider>.value(value: apps),
      ],
      child: const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: [Locale('en')],
        home: Scaffold(body: SizedBox(key: Key('deep-link-host'))),
      ),
    ));
    return (messages: messages, apps: apps);
  }

  testWidgets('local fork /apps/<id> deep link is rejected without app lookup or detail page', (tester) async {
    final host = await pumpDeepLinkHost(tester);
    final context = tester.element(find.byKey(const Key('deep-link-host')));

    final opened = await openHomeDeepLink(
      context,
      HomeDeepLink.parse('/apps/legacy-agent')!,
      openSettings: () async {},
      localForkOverride: true,
    );
    await tester.pump();

    expect(opened, isFalse);
    expect(host.apps.lookupCalls, 0);
    expect(find.byType(AppDetailPage), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('upstream /apps/<id> deep link still looks up the app', (tester) async {
    final host = await pumpDeepLinkHost(tester);
    host.apps.lookupFindsApp = false;
    final context = tester.element(find.byKey(const Key('deep-link-host')));

    final opened = await openHomeDeepLink(
      context,
      HomeDeepLink.parse('/apps/legacy-agent')!,
      openSettings: () async {},
      localForkOverride: false,
    );
    await tester.pump();

    expect(opened, isFalse);
    expect(host.apps.lookupCalls, 1);
    expect(host.apps.lookedUpId, 'legacy-agent');
    expect(find.byType(AppDetailPage), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('local fork legacy /chat/<app-id> opens normal chat without app lookup or initial message',
      (tester) async {
    final host = await pumpDeepLinkHost(tester, selectedChatAppId: 'legacy-selected');
    final context = tester.element(find.byKey(const Key('deep-link-host')));

    final opened = await openHomeDeepLink(
      context,
      HomeDeepLink.parse('/chat/legacy-agent?draft=Keep')!,
      openSettings: () async {},
      canOpen: () => host.messages.refreshCalls == 0,
      localForkOverride: true,
    );

    expect(opened, isFalse);
    expect(host.messages.refreshCalls, 1);
    expect(host.apps.lookupCalls, 0);
    expect(host.apps.selectedChatAppId, '');
    expect(host.messages.sendInitialCalls, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('local fork normal /chat still refreshes without selecting an app or sending a greeting', (tester) async {
    final host = await pumpDeepLinkHost(tester, selectedChatAppId: 'legacy-selected');
    final context = tester.element(find.byKey(const Key('deep-link-host')));

    final opened = await openHomeDeepLink(
      context,
      HomeDeepLink.parse('/chat?draft=Keep')!,
      openSettings: () async {},
      canOpen: () => host.messages.refreshCalls == 0,
      localForkOverride: true,
    );

    expect(opened, isFalse);
    expect(host.messages.refreshCalls, 1);
    expect(host.apps.lookupCalls, 0);
    expect(host.apps.selectedChatAppId, '');
    expect(host.messages.sendInitialCalls, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('upstream /chat/<app-id> keeps selecting the app and sending its initial message', (tester) async {
    final host = await pumpDeepLinkHost(tester);
    final context = tester.element(find.byKey(const Key('deep-link-host')));

    final opened = await openHomeDeepLink(
      context,
      HomeDeepLink.parse('/chat/legacy-agent?draft=Keep')!,
      openSettings: () async {},
      canOpen: () => host.messages.refreshCalls == 0,
      localForkOverride: false,
    );

    expect(opened, isFalse);
    expect(host.messages.refreshCalls, 1);
    expect(host.apps.lookupCalls, 1);
    expect(host.apps.lookedUpId, 'legacy-agent');
    expect(host.apps.selectedChatAppId, 'legacy-agent');
    expect(host.messages.sendInitialCalls, 1);
    expect(host.messages.initialApp?.id, 'legacy-agent');
    await tester.pumpWidget(const SizedBox());
  });
}
