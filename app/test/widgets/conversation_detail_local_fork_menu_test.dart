import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/http/api/chat_sessions.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/backend/schema/conversation_v3.dart';
import 'package:omi/backend/schema/message.dart';
import 'package:omi/backend/schema/structured.dart';
import 'package:omi/env/local_fork.dart' show localFork;
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/chat/page.dart';
import 'package:omi/pages/conversation_detail/conversation_detail_provider.dart';
import 'package:omi/pages/conversation_detail/page.dart';
import 'package:omi/pages/conversation_detail/widgets/ask_agent_sheet.dart';
import 'package:omi/providers/app_provider.dart';
import 'package:omi/providers/connectivity_provider.dart';
import 'package:omi/providers/conversation_provider.dart';
import 'package:omi/providers/conversations_v3_provider.dart';
import 'package:omi/providers/folder_provider.dart';
import 'package:omi/providers/home_provider.dart';
import 'package:omi/providers/integration_provider.dart';
import 'package:omi/providers/message_provider.dart';
import 'package:omi/providers/voice_recorder_provider.dart';
import 'package:omi/ui/ui.dart';
import 'package:omi/utils/platform/platform_manager.dart';

ServerConversation _conversation(
  String id, {
  bool isLocked = false,
  bool discarded = false,
  ConversationStatus status = ConversationStatus.completed,
  ConversationV3Fields? v3,
}) =>
    ServerConversation(
      id: id,
      createdAt: DateTime(2026, 10, 15, 10),
      structured: Structured('Weekly product sync', 'Overview'),
      status: status,
      isLocked: isLocked,
      discarded: discarded,
      v3: v3,
    );

class _EmptySessions extends ChatSessionsApi {
  @override
  Future<ApiResult<List<ServerMessage>>> messages(String id, {int offset = 0, int limit = 100}) async =>
      const ApiSuccess([]);

  @override
  Future<ApiResult<String>> title(String id, List<ServerMessage> messages) async => const ApiSuccess('Title');
}

class _QuietMessages extends MessageProvider {
  _QuietMessages() : super(sessionsApi: _EmptySessions());

  @override
  Future<void> fetchChatApps() async {}

  @override
  Future<void> refreshMessages({bool dropdownSelected = false}) async {}
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupAppLocalizations(const Locale('en'));

  setUp(() async {
    SharedPreferences.setMockInitialValues({'uid': 'u1'});
    await SharedPreferencesUtil.init();
    PlatformManager.initializeForLocalHarness();
    OmiColors.active = OmiColors.forBrightness(Brightness.light);
  });
  tearDown(() => OmiColors.active = OmiColors.forBrightness(Brightness.light));

  Future<void> pumpPage(WidgetTester tester, ServerConversation item, {bool liveV3 = false}) async {
    tester.view.physicalSize = const Size(1179, 2556);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final conversations = ConversationProvider(isSignedIn: () => false);
    final apps = AppProvider();
    final detail = ConversationDetailProvider();
    final folders = FolderProvider(foldersFetcher: () async => []);
    final messages = _QuietMessages();
    final voice = VoiceRecorderProvider();
    final home = HomeProvider();
    final connectivity = ConnectivityProvider();
    final integration = IntegrationProvider(
      fetchStatus: (_) async => null,
      saveStatus: (_, __) async => false,
      deleteStatus: (_) async => false,
      persistPref: (_, __) async {},
    );
    final v3 = liveV3
        ? ConversationsV3Provider(
            fetchLive: () async => const ApiFailure(ApiProblem(ApiProblemKind.transport)),
            uid: () => SharedPreferencesUtil().uid,
          )
        : null;
    addTearDown(() {
      conversations.dispose();
      apps.dispose();
      detail.dispose();
      folders.dispose();
      messages.dispose();
      voice.dispose();
      home.dispose();
      connectivity.dispose();
      integration.dispose();
      v3?.dispose();
    });

    conversations.conversations = [item];
    conversations.conversationDetailsFetcherOverride = (id) async => item;
    detail.setProviders(apps, conversations);
    detail.setCachedConversation(item);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ConversationDetailProvider>.value(value: detail),
          ChangeNotifierProvider<ConversationProvider>.value(value: conversations),
          ChangeNotifierProvider<AppProvider>.value(value: apps),
          ChangeNotifierProvider<FolderProvider>.value(value: folders),
          ChangeNotifierProvider<MessageProvider>.value(value: messages),
          ChangeNotifierProvider<VoiceRecorderProvider>.value(value: voice),
          ChangeNotifierProvider<HomeProvider>.value(value: home),
          ChangeNotifierProvider<ConnectivityProvider>.value(value: connectivity),
          ChangeNotifierProvider<IntegrationProvider>.value(value: integration),
          if (v3 != null) ChangeNotifierProvider<ConversationsV3Provider>.value(value: v3),
        ],
        child: MaterialApp(
          theme: buildOmiTheme(brightness: Brightness.light),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en')],
          home: ConversationDetailPage(conversation: item),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('conversation_more')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('completed conversation menu asks locally in the local fork and links events upstream', (tester) async {
    final item = _conversation('c-1');
    await pumpPage(tester, item);
    await openMenu(tester);

    expect(find.text(l10n.linkEvent), localFork ? findsNothing : findsOneWidget);
    expect(find.text(l10n.askAboutConversation), findsOneWidget);

    await tester.tap(find.text(l10n.askAboutConversation));
    await _settle(tester);

    if (localFork) {
      expect(find.byType(ChatPage), findsOneWidget);
      final chat = tester.widget<ChatPage>(find.byType(ChatPage));
      expect(chat.initialChatContext?.type, 'conversation');
      expect(chat.initialChatContext?.id, item.id);
      expect(chat.initialChatContext?.title, item.structured.title);
      expect(find.byType(AskAgentSheet), findsNothing);
      expect(find.byKey(const ValueKey('ask_agent_question')), findsNothing);
    } else {
      expect(find.byType(AskAgentSheet), findsOneWidget);
      expect(find.byType(ChatPage), findsNothing);
      expect(find.byKey(const ValueKey('ask_agent_question')), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
  });

  for (final variant in ['locked', 'discarded']) {
    testWidgets('$variant conversation keeps Ask protected and hides link event in the local fork', (tester) async {
      final item = variant == 'locked'
          ? _conversation('c-$variant', isLocked: true)
          : _conversation('c-$variant', discarded: true);
      await pumpPage(tester, item);
      await openMenu(tester);

      expect(find.text(l10n.askAboutConversation), findsNothing);
      expect(find.text(l10n.linkEvent), localFork ? findsNothing : findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('live conversation keeps Ask available but never links an event', (tester) async {
    final item = _conversation(
      'c-live',
      status: ConversationStatus.in_progress,
      v3: const ConversationV3Fields(kind: 'conversation', tileState: ConversationTileState.live),
    );
    await pumpPage(tester, item, liveV3: true);
    await openMenu(tester);

    expect(find.text(l10n.linkEvent), findsNothing);
    expect(find.text(l10n.askAboutConversation), findsOneWidget);
    await tester.tap(find.text(l10n.askAboutConversation));
    await _settle(tester);

    if (localFork) {
      expect(find.byType(ChatPage), findsOneWidget);
      expect(tester.widget<ChatPage>(find.byType(ChatPage)).initialChatContext?.id, item.id);
      expect(find.byType(AskAgentSheet), findsNothing);
    } else {
      expect(find.byType(AskAgentSheet), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
  });
}
