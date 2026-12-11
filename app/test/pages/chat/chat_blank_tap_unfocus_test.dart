/// Tapping blank areas of the chat page dismisses the keyboard.
///
/// The body's GestureDetector relied on the default HitTestBehavior.deferToChild, so it was
/// only a hit target where a child was. The loading state (a centered spinner) and the
/// greeting leave large blank regions inside the Expanded, and a tap there never reached
/// onTap — the keyboard stayed open (B7d, K40). It is opaque now: the whole body takes the
/// tap, and the tap stops there instead of reaching the page painted underneath the
/// transparent chat sheet route.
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
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/chat/chat_route.dart';
import 'package:omi/pages/chat/page.dart';
import 'package:omi/providers/app_provider.dart';
import 'package:omi/providers/connectivity_provider.dart';
import 'package:omi/providers/home_provider.dart';
import 'package:omi/providers/integration_provider.dart';
import 'package:omi/providers/message_provider.dart';
import 'package:omi/providers/voice_recorder_provider.dart';
import 'package:omi/utils/platform/platform_manager.dart';

const _input = ValueKey('omi.chat.input');

ServerMessage _message(String id, String text, MessageSender sender) =>
    ServerMessage(id, DateTime.utc(2026, 12, 11), text, sender, MessageType.text, null, false, [], [], []);

class _EmptySessions extends ChatSessionsApi {
  @override
  Future<ApiResult<List<ServerMessage>>> messages(String id, {int offset = 0, int limit = 100}) async =>
      const ApiSuccess([]);

  @override
  Future<ApiResult<String>> title(String id, List<ServerMessage> messages) async => const ApiSuccess('Title');
}

/// No network, no chat-app fetch: the test drives the projection directly.
class _QuietMessages extends MessageProvider {
  _QuietMessages() : super(sessionsApi: _EmptySessions());

  @override
  Future<void> fetchChatApps() async {}

  @override
  Future refreshMessages({bool dropdownSelected = false}) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    PlatformManager.initializeForLocalHarness();
  });

  /// The page underneath has its own tap target, so a pass-through is observable.
  Future<int Function()> pumpChatSheet(WidgetTester tester, MessageProvider provider) async {
    var underTaps = 0;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<MessageProvider>.value(value: provider),
          ChangeNotifierProvider(create: (_) => ConnectivityProvider()),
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
        child: MaterialApp(
          theme: ThemeData.dark(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en')],
          home: Builder(
            builder: (context) => Scaffold(
              body: GestureDetector(
                key: const Key('under_page'),
                behavior: HitTestBehavior.opaque,
                onTap: () => underTaps++,
                child: SizedBox.expand(
                  child: Center(
                    child: TextButton(
                      onPressed: () => openChatSheet<void>(context, const ChatPage()),
                      child: const Text('Open chat'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open chat'));
    // The chat sheet rises and the entrance plays (both finite). Fixed pumps, not
    // pumpAndSettle: the loading state's OmiSpinner animates forever and would
    // never settle.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    return () => underTaps;
  }

  bool inputHasFocus(WidgetTester tester) => tester.widget<TextField>(find.byKey(_input)).focusNode!.hasFocus;

  Future<void> focusInput(WidgetTester tester) async {
    await tester.tap(find.byKey(_input));
    await tester.pump();
    expect(inputHasFocus(tester), isTrue, reason: 'the test needs the field focused first');
  }

  void sizeScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('a blank tap dismisses the keyboard while the chat is still loading', (tester) async {
    sizeScreen(tester);
    final provider = _QuietMessages()..isLoadingMessages = true;
    addTearDown(provider.dispose);
    final underTaps = await pumpChatSheet(tester, provider);

    await focusInput(tester);
    // The loading state is one centered spinner: everything around it is blank.
    await tester.tapAt(const Offset(200, 500));
    await tester.pump(const Duration(milliseconds: 300));

    expect(inputHasFocus(tester), isFalse, reason: 'a blank tap must reach the page and unfocus');
    expect(underTaps(), 0, reason: 'the tap must not fall through to the page behind the sheet');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a blank tap dismisses the keyboard on the empty greeting page', (tester) async {
    sizeScreen(tester);
    final provider = _QuietMessages();
    addTearDown(provider.dispose);
    final underTaps = await pumpChatSheet(tester, provider);

    expect(find.byKey(const Key('chat_greeting_rise')), findsOneWidget);
    await focusInput(tester);
    // Below the greeting content, above the composer.
    await tester.tapAt(const Offset(200, 900));
    await tester.pump(const Duration(milliseconds: 300));

    expect(inputHasFocus(tester), isFalse);
    expect(underTaps(), 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a blank tap dismisses the keyboard with a transcript on screen', (tester) async {
    sizeScreen(tester);
    final provider = _QuietMessages()
      ..messages = [
        _message('q1', 'How did the meeting go?', MessageSender.human),
        _message('a1', 'It went well.', MessageSender.ai),
      ];
    addTearDown(provider.dispose);
    final underTaps = await pumpChatSheet(tester, provider);

    expect(find.text('It went well.'), findsOneWidget);
    await focusInput(tester);
    // Empty space in the transcript, below the last message.
    await tester.tapAt(const Offset(200, 900));
    await tester.pump(const Duration(milliseconds: 300));

    expect(inputHasFocus(tester), isFalse);
    expect(underTaps(), 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tapping the input itself keeps the keyboard up', (tester) async {
    sizeScreen(tester);
    final provider = _QuietMessages()..isLoadingMessages = true;
    addTearDown(provider.dispose);
    await pumpChatSheet(tester, provider);

    await focusInput(tester);
    await tester.tap(find.byKey(_input));
    await tester.pump(const Duration(milliseconds: 300));

    expect(inputHasFocus(tester), isTrue, reason: 'the composer must not dismiss its own keyboard');
    await tester.pumpWidget(const SizedBox());
  });
}
