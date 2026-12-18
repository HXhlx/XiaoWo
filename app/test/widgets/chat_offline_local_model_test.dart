/// The composer's offline gate. The local fork keeps chat usable only while
/// the resolved llm route is local-llm, its effective model is downloaded, and
/// the question carries no attachment. Every other case keeps the upstream
/// connectivity gate.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visibility_detector/visibility_detector.dart';

import 'package:omi/backend/http/api/chat_sessions.dart';
import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/http/streaming_error.dart';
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

class _OnlineConnectivity extends ConnectivityProvider {
  @override
  bool get isConnected => true;
}

class _VoiceRecorder extends VoiceRecorderProvider {
  VoiceRecorderState _state = VoiceRecorderState.recording;
  Function(String transcript, bool autoSend)? onTranscriptReady;

  @override
  VoiceRecorderState get state => _state;

  @override
  bool get isActive => _state != VoiceRecorderState.idle;

  @override
  bool get isRecording => _state == VoiceRecorderState.recording;

  @override
  void setCallbacks({Function(String transcript, bool autoSend)? onTranscriptReady, VoidCallback? onClose}) {
    this.onTranscriptReady = onTranscriptReady;
  }

  @override
  Future<void> startRecording() async {}

  @override
  Future<void> processRecording() async {}

  @override
  void requestAutoSendOnNextTranscript() {}

  @override
  Future<void> close() async {
    _state = VoiceRecorderState.idle;
    notifyListeners();
  }

  @override
  Future<void> discardRecording() async {
    _state = VoiceRecorderState.idle;
    notifyListeners();
  }
}

class _QuietMessages extends MessageProvider {
  _QuietMessages(ChatSessionsApi sessions) : super(sessionsApi: sessions);

  @override
  Future<void> fetchChatApps() async {}

  @override
  Future refreshMessages({bool dropdownSelected = false}) async {}
}

ProviderApi _providerApi({
  required Map<String, Object?> settings,
  required Map<String, Object?> active,
  void Function(String call)? onCall,
}) =>
    ProviderApi(
      send: (method, path, body) async {
        onCall?.call('$method $path');
        final payload = switch (path) {
          'v1/provider/settings' => settings,
          'v1/provider/active' => active,
          _ => null,
        };
        if (payload == null) return http.Response('{"detail":"Not Found"}', 404);
        return http.Response(jsonEncode(payload), 200, headers: {'content-type': 'application/json'});
      },
    );

ServerMessage _aiWithFollowUp(String question) => ServerMessage(
      'a1',
      DateTime.utc(2026, 12, 18),
      'Answer',
      MessageSender.ai,
      MessageType.text,
      null,
      false,
      [],
      [],
      [],
      contentBlocks: [
        {'type': 'followUp', 'text': question},
      ],
    );

Map<String, Object?> _llmSettings({String primary = 'local-llm', Map<String, String>? selected}) => {
      'version': 1,
      'accounts': [
        {
          'id': 'local-llm',
          if (selected != null) 'selectedModels': selected,
        },
      ],
      'routing': {
        'llm': {'primary': primary, 'fallbacks': <String>[]},
      },
    };

Widget _chat({
  required MessageProvider provider,
  required bool connected,
  bool localFork = true,
  Future<bool> Function()? eligible,
  ProviderApi? providerApi,
  Future<bool> Function(String modelId)? modelDownloaded,
  VoiceRecorderProvider? voice,
}) {
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: const [Locale('en')],
    builder: (context, child) =>
        MediaQuery(data: MediaQuery.of(context).copyWith(disableAnimations: true), child: child!),
    home: MultiProvider(
      providers: [
        ChangeNotifierProvider<MessageProvider>.value(value: provider),
        ChangeNotifierProvider<ConnectivityProvider>(
          create: (_) => connected ? _OnlineConnectivity() : _OfflineConnectivity(),
        ),
        ChangeNotifierProvider(create: (_) => HomeProvider()),
        ChangeNotifierProvider<VoiceRecorderProvider>(create: (_) => voice ?? VoiceRecorderProvider()),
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
        offlineChatEligibleOverride: eligible,
        providerApiOverride: providerApi,
        modelDownloadedOverride: modelDownloaded,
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

  Future<MessageProvider> pumpChat(
    WidgetTester tester, {
    Future<bool> Function()? eligible,
    bool withAttachment = false,
    bool connected = false,
    bool localFork = true,
    MessageProvider? provider,
    ProviderApi? providerApi,
    Future<bool> Function(String modelId)? modelDownloaded,
    VoiceRecorderProvider? voice,
  }) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    provider ??= _QuietMessages(_Sessions())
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

    await tester.pumpWidget(_chat(
      provider: provider,
      connected: connected,
      localFork: localFork,
      eligible: eligible,
      providerApi: providerApi,
      modelDownloaded: modelDownloaded,
      voice: voice,
    ));
    await tester.pumpAndSettle();
    if (voice == null) {
      await tester.enterText(find.byKey(const ValueKey('omi.chat.input')), 'Anybody there?');
      await tester.pump();
    }
    return provider;
  }

  bool sendEnabled(WidgetTester tester) =>
      tester.widget<GestureDetector>(find.byKey(const ValueKey('omi.chat.send'))).onTap != null;

  testWidgets('local route with a downloaded model sends offline, no offline hint', (tester) async {
    final provider = await pumpChat(tester, eligible: () async => true);

    expect(sendEnabled(tester), isTrue);
    expect(find.text("You're offline. Reconnect to send messages."), findsNothing);

    await tester.tap(find.byKey(const ValueKey('omi.chat.send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(provider.messages.any((m) => m.text == 'Anybody there?'), isTrue);
  });

  testWidgets('offline-ready empty chat shows the greeting and usable starter prompts', (tester) async {
    final provider = await pumpChat(tester, eligible: () async => true);

    expect(find.text('No internet connection'), findsNothing);
    expect(find.byKey(const Key('chat_greeting_rise')), findsOneWidget);
    final starter = find.byKey(const Key('chat_starter_capabilities'));
    expect(starter, findsOneWidget);
    final prompt = tester.widget<Text>(find.descendant(of: starter, matching: find.byType(Text))).data!;

    await tester.tap(starter);
    await tester.pump();
    final input = tester.widget<TextField>(find.byKey(const ValueKey('omi.chat.input')));
    expect(input.controller!.text, prompt);

    await tester.tap(find.byKey(const ValueKey('omi.chat.send')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(provider.messages.any((m) => m.text == prompt), isTrue);
  });

  testWidgets('offline-ready follow-up suggestion is shown and sends with the local model', (tester) async {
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
      }
      ..addMessage(_aiWithFollowUp('What should I do next?'));
    await pumpChat(tester, provider: provider, eligible: () async => true);

    expect(find.text('No internet connection'), findsNothing);
    expect(find.byKey(const Key('chat_followup_suggestions')), findsOneWidget);
    final chip = find.byKey(const Key('chat_followup_chip'));
    expect(chip, findsOneWidget);

    await tester.tap(chip);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(provider.messages.any((m) => m.text == 'What should I do next?'), isTrue);
  });

  testWidgets('a downloaded model is not enough when the route is cloud', (tester) async {
    await pumpChat(tester, eligible: () async => false);

    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
    expect(find.text('No internet connection'), findsOneWidget);
    expect(find.byKey(const Key('chat_starter_goal')), findsNothing);
  });

  testWidgets('not-ready offline chat keeps the no-internet greeting and hides suggestions and follow-up',
      (tester) async {
    final provider = await pumpChat(tester, eligible: () async => false);

    expect(find.text('No internet connection'), findsOneWidget);
    expect(find.byKey(const Key('chat_starter_goal')), findsNothing);

    provider.addMessage(_aiWithFollowUp('What should I do next?'));
    await tester.pump();
    expect(find.byKey(const Key('chat_followup_suggestions')), findsNothing);
  });

  testWidgets('upstream offline chat keeps the no-internet greeting and hides suggestions and follow-up',
      (tester) async {
    final provider = await pumpChat(tester, localFork: false, eligible: () async => true);

    expect(find.text('No internet connection'), findsOneWidget);
    expect(find.byKey(const Key('chat_starter_goal')), findsNothing);

    provider.addMessage(_aiWithFollowUp('What should I do next?'));
    await tester.pump();
    expect(find.byKey(const Key('chat_followup_suggestions')), findsNothing);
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

  testWidgets('a provider change closes the gate immediately while the new probe is pending', (tester) async {
    var calls = 0;
    Completer<bool>? pending;
    Future<bool> eligible() {
      calls++;
      if (calls == 1) return Future.value(true);
      pending = Completer<bool>();
      return pending!.future;
    }

    await pumpChat(tester, eligible: eligible);
    expect(calls, 1);
    expect(sendEnabled(tester), isTrue);

    ProviderApi.revisions.value++;
    await tester.pump();
    expect(calls, 2);
    // The old true decision must not stay active while the new probe waits.
    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);

    pending!.complete(true);
    await tester.pumpAndSettle();
    expect(sendEnabled(tester), isTrue);
  });

  testWidgets('overlapping resume probes with the same revision discard the older result', (tester) async {
    final first = Completer<bool>();
    final second = Completer<bool>();
    var calls = 0;
    Future<bool> eligible() {
      calls++;
      return calls == 1 ? first.future : second.future;
    }

    await pumpChat(tester, eligible: eligible);
    expect(calls, 1);
    expect(sendEnabled(tester), isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(calls, 2);

    second.complete(true);
    await tester.pumpAndSettle();
    expect(sendEnabled(tester), isTrue);

    // Same provider revision: only the per-probe sequence can reject this one.
    first.complete(false);
    await tester.pumpAndSettle();
    expect(sendEnabled(tester), isTrue);
  });

  testWidgets('an attachment keeps the upstream gate even with a ready local model', (tester) async {
    final provider = await pumpChat(tester, eligible: () async => true, withAttachment: true);

    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
    expect(find.text('No internet connection'), findsOneWidget);
    expect(find.byKey(const Key('chat_starter_goal')), findsNothing);

    provider.addMessage(_aiWithFollowUp('What should I do next?'));
    await tester.pump();
    expect(find.byKey(const Key('chat_followup_suggestions')), findsNothing);
  });

  testWidgets('an online attachment stays sendable even when the offline gate is closed', (tester) async {
    await pumpChat(tester, eligible: () async => false, withAttachment: true, connected: true);

    expect(sendEnabled(tester), isTrue);
    expect(find.text("You're offline. Reconnect to send messages."), findsNothing);
  });

  testWidgets('an in-flight upload or uploaded file keeps the offline gate closed', (tester) async {
    final provider = await pumpChat(tester, eligible: () async => true);
    expect(sendEnabled(tester), isTrue);

    provider.setMultiUploadingFileStatus(['/tmp/xw-offline-upload'], true);
    await tester.pump();
    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
    expect(find.text('No internet connection'), findsOneWidget);
    expect(find.byKey(const Key('chat_starter_goal')), findsNothing);

    provider.setMultiUploadingFileStatus(['/tmp/xw-offline-upload'], false);
    await tester.pump();
    expect(sendEnabled(tester), isTrue);
    expect(find.text('No internet connection'), findsNothing);

    provider.uploadedFiles.add(
      MessageFile('openai', null, 'photo.png', 'image/png', 'file-1', DateTime.utc(2026, 12, 18), null),
    );
    provider.notifyListeners();
    await tester.pump();
    expect(sendEnabled(tester), isFalse);
    expect(find.text('No internet connection'), findsOneWidget);
  });

  testWidgets('offline local build does not open attachment uploads from the attach button', (tester) async {
    await pumpChat(tester, eligible: () async => true);

    await tester.tap(find.byTooltip('Add attachment'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.text('Take Photo'), findsNothing);
    expect(find.text('Photo Library'), findsNothing);
    expect(find.text('Choose File'), findsNothing);
  });

  testWidgets('online local build keeps the attachment menu available', (tester) async {
    await pumpChat(tester, eligible: () async => false, connected: true);

    await tester.tap(find.byTooltip('Add attachment'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.text('Photo Library'), findsOneWidget);
    expect(find.text('Choose File'), findsOneWidget);
  });

  testWidgets('upstream offline build keeps the attachment menu available', (tester) async {
    await pumpChat(tester, eligible: () async => false, localFork: false);

    await tester.tap(find.byTooltip('Add attachment'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(find.text('Photo Library'), findsOneWidget);
    expect(find.text('Choose File'), findsOneWidget);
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

    // The older probe now lands with true, but its sequence is stale.
    oldest.complete(true);
    await tester.pumpAndSettle();
    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
  });

  testWidgets('voice auto-send cannot bypass the offline gate and keeps the transcript as draft', (tester) async {
    final voice = _VoiceRecorder();
    final provider = await pumpChat(tester, eligible: () async => false, voice: voice);
    expect(voice.onTranscriptReady, isNotNull);

    voice.onTranscriptReady!('spoken question', true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(provider.messages, isEmpty, reason: 'the voice send must not reach the provider');
    expect(provider.sendingMessage, isFalse);
    expect(SharedPreferencesUtil().chatMessageDraft, 'spoken question');
    final input = tester.widget<TextField>(find.byKey(const ValueKey('omi.chat.input')));
    expect(input.controller!.text, 'spoken question');
  });

  testWidgets('voice auto-send still sends offline when the local model is ready', (tester) async {
    final voice = _VoiceRecorder();
    final provider = await pumpChat(tester, eligible: () async => true, voice: voice);
    expect(voice.onTranscriptReady, isNotNull);

    voice.onTranscriptReady!('spoken question', true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(provider.messages.any((m) => m.text == 'spoken question'), isTrue);
  });

  testWidgets('voice auto-send with an attachment cannot bypass the offline gate', (tester) async {
    final voice = _VoiceRecorder();
    final provider = await pumpChat(tester, eligible: () async => true, voice: voice);
    provider.selectedFiles.add(File('/tmp/xw-offline-attachment.png'));
    provider.selectedFileTypes.add('image');
    provider.notifyListeners();
    await tester.pump();

    voice.onTranscriptReady!('spoken question', true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(provider.messages, isEmpty);
    expect(SharedPreferencesUtil().chatMessageDraft, 'spoken question');
  });

  testWidgets('offline retry of a failed reply with attachments is blocked', (tester) async {
    var calls = 0;
    final provider = _QuietMessages(_Sessions())
      ..chatSessionId = 'offline-session'
      ..uploadedFiles.add(
        MessageFile('openai', null, 'photo.png', 'image/png', 'file-1', DateTime.utc(2026, 12, 18), null),
      )
      ..replyStreamOverride = (text, {appId, filesId, context, chatSessionId}) async* {
        calls++;
        throw const ChatStreamException(ChatStreamFailureClass.offline);
      };
    provider.addMessageLocally('photo question');
    await provider.sendMessageStreamToServer('photo question');
    expect(calls, 1);
    final failed = provider.messages.last;
    expect(provider.failedReplyHasFiles(failed), isTrue);

    await pumpChat(tester, provider: provider, eligible: () async => true);
    expect(find.text('Try Again'), findsOneWidget);

    await tester.tap(find.text('Try Again'));
    await tester.pump(const Duration(milliseconds: 100));

    expect(calls, 1, reason: 'an attachment retry still needs the network');
    expect(provider.sendingMessage, isFalse);
    expect(provider.isReplyFailed(failed), isTrue);
  });

  testWidgets('offline retry of a plain text failure still sends with the local model', (tester) async {
    var calls = 0;
    final provider = _QuietMessages(_Sessions())
      ..chatSessionId = 'offline-session'
      ..replyStreamOverride = (text, {appId, filesId, context, chatSessionId}) async* {
        calls++;
        if (calls == 1) throw const ChatStreamException(ChatStreamFailureClass.offline);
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
    provider.addMessageLocally('plain question');
    await provider.sendMessageStreamToServer('plain question');
    expect(calls, 1);
    final failed = provider.messages.last;
    expect(provider.failedReplyHasFiles(failed), isFalse);

    await pumpChat(tester, provider: provider, eligible: () async => true);
    await tester.tap(find.text('Try Again'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(calls, 2);
    expect(provider.isReplyFailed(failed), isFalse);
    expect(provider.messages.any((m) => m.text == 'Local reply'), isTrue);
  });

  testWidgets('unpicked default model resolves and allows offline chat through the real resolver', (tester) async {
    final seen = <String>[];
    final api = _providerApi(
      settings: _llmSettings(),
      active: {
        'llm': ['local-llm']
      },
    );

    await pumpChat(
      tester,
      providerApi: api,
      modelDownloaded: (modelId) async {
        seen.add(modelId);
        return modelId == 'edge-llama-qwen3.5-0.8b-q4_k_m';
      },
    );

    expect(sendEnabled(tester), isTrue);
    expect(seen, ['edge-llama-qwen3.5-0.8b-q4_k_m']);
  });

  testWidgets('a remote configured service cannot unlock offline chat in the page', (tester) async {
    Env.overrideApiBaseUrl('https://api.omiapi.com/');
    addTearDown(Env.clearApiBaseUrlOverrideForTesting);
    var calls = 0;
    final api = _providerApi(
      settings: _llmSettings(),
      active: {
        'llm': ['local-llm']
      },
      onCall: (_) => calls++,
    );

    await pumpChat(
      tester,
      providerApi: api,
      modelDownloaded: (_) async => true,
    );

    expect(sendEnabled(tester), isFalse);
    expect(find.text("You're offline. Reconnect to send messages."), findsOneWidget);
    expect(calls, 0);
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
