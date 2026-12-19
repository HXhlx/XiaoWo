import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart' show BleAudioCodec;
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/backend/schema/structured.dart';
import 'package:omi/backend/schema/transcript_segment.dart';
import 'package:omi/env/env.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/conversation_detail/conversation_detail_provider.dart';
import 'package:omi/pages/conversation_detail/page.dart';
import 'package:omi/providers/app_provider.dart';
import 'package:omi/providers/connectivity_provider.dart';
import 'package:omi/providers/conversation_provider.dart';
import 'package:omi/providers/folder_provider.dart';
import 'package:omi/providers/integration_provider.dart';
import 'package:omi/providers/people_provider.dart';
import 'package:omi/services/playback/local_conversation_audio.dart';
import 'package:omi/services/playback/local_playback.dart';
import 'package:omi/services/wals/wal.dart';
import 'package:omi/utils/audio/audio_timeline_mapper.dart';
import 'package:omi/utils/platform/platform_manager.dart';
import 'package:omi/widgets/conversation_bottom_bar.dart';

import '../helpers/canned_conversation_audio_http.dart';
import '../helpers/fake_audio_player.dart';

class _ProbeEnv implements EnvFields {
  @override
  String? get apiBaseUrl => 'https://audio.test/';
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

final _start = DateTime.utc(2026, 11, 28, 9);

Wal _wal(int offset) => Wal(
      timerStart: _start.millisecondsSinceEpoch ~/ 1000 + offset,
      codec: BleAudioCodec.opus,
      seconds: 60,
      status: WalStatus.synced,
      storage: WalStorage.disk,
      device: 'omi',
      filePath: 'audio_omi_$offset.bin',
      conversationId: 'conv-local',
      ownerUid: 'uid',
    );

Wal _wal16() => Wal(
      timerStart: _start.millisecondsSinceEpoch ~/ 1000,
      codec: BleAudioCodec.opus,
      seconds: 16,
      status: WalStatus.synced,
      storage: WalStorage.disk,
      device: 'omi',
      filePath: 'audio_omi_16s.bin',
      conversationId: 'conv-local',
      ownerUid: 'uid',
    );

LocalConversationAudio _full() => LocalConversationAudio.match(
      ServerConversation(
        id: 'conv-local',
        createdAt: _start,
        startedAt: _start,
        finishedAt: _start.add(const Duration(minutes: 2)),
        structured: Structured('t', ''),
      ),
      [_wal(0), _wal(60)],
      ownerUid: 'uid',
    );

void main() {
  setUpAll(() {
    Env.init(_ProbeEnv());
    Env.overrideApiBaseUrl('https://audio.test/');
    HttpOverrides.global = CannedConversationAudioHttpOverrides();
  });
  tearDownAll(() {
    Env.clearApiBaseUrlOverrideForTesting();
    HttpOverrides.global = null;
  });
  setUp(PlatformManager.initializeForLocalHarness);

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 30));
    }
  }

  void Function(String?, {int? wrapWidth})? previousDebugPrint;

  void stopCapturingSeekLog() {
    if (previousDebugPrint != null) debugPrint = previousDebugPrint!;
    previousDebugPrint = null;
  }

  List<String> captureSeekLog() {
    final lines = <String>[];
    previousDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => lines.add(message ?? '');
    addTearDown(stopCapturingSeekLog);
    return lines;
  }

  final searchLines = [
    TranscriptSegment(
        id: 'green',
        text: 'green line',
        speaker: 'SPEAKER_00',
        isUser: false,
        personId: 'p',
        start: 0,
        end: 7.84,
        translations: const []),
    TranscriptSegment(
        id: 'red',
        text: 'red line',
        speaker: 'SPEAKER_00',
        isUser: false,
        personId: 'p',
        start: 7.84,
        end: 15.36,
        translations: const []),
  ];

  ServerConversation searchRow() => ServerConversation(
        id: 'conv-local',
        createdAt: _start,
        startedAt: _start,
        finishedAt: _start.add(const Duration(seconds: 16)),
        structured: Structured('Search hit', ''),
        transcriptSegments: searchLines,
      );

  ServerConversation searchHydrated() => searchRow().withAudio(
        [
          AudioFile(
              id: 'a',
              uid: 'uid',
              conversationId: 'conv-local',
              chunkTimestamps: const [],
              duration: 15.36,
              startedAt: _start)
        ],
        ConversationAudioInfo(
          duration: 15.36,
          capturedDuration: 15.36,
          spans: const [ConversationAudioSpan(fileId: 'a', wallOffset: 0, artifactOffset: 0, len: 15.36)],
        ),
      );

  /// The same 16 s recording the phone holds, added as server audio: no source change for playback.
  ServerConversation searchHydrated16() => searchRow().withAudio(
        [
          AudioFile(
              id: 'a',
              uid: 'uid',
              conversationId: 'conv-local',
              chunkTimestamps: const [],
              duration: 16,
              startedAt: _start)
        ],
        ConversationAudioInfo(
          duration: 16,
          capturedDuration: 16,
          spans: const [ConversationAudioSpan(fileId: 'a', wallOffset: 0, artifactOffset: 0, len: 16)],
        ),
      );

  LocalConversationAudio full16() => LocalConversationAudio.match(searchRow(), [_wal16()], ownerUid: 'uid');

  ({List<List<String>> leased, List<List<String>> released}) recordLocalLeases() {
    final leased = <List<String>>[];
    final released = <List<String>>[];
    final previousLease = LocalPlayback.lease;
    final previousRelease = LocalPlayback.release;
    LocalPlayback.lease = (ids) => leased.add(ids.toList());
    LocalPlayback.release = (ids) => released.add(ids.toList());
    addTearDown(() {
      LocalPlayback.lease = previousLease;
      LocalPlayback.release = previousRelease;
    });
    return (leased: leased, released: released);
  }

  final gapLines = [
    TranscriptSegment(
        id: 'first',
        text: 'first line',
        speaker: 'SPEAKER_00',
        isUser: false,
        personId: 'p',
        start: 0,
        end: 60,
        translations: const []),
    TranscriptSegment(
        id: 'second',
        text: 'second line',
        speaker: 'SPEAKER_00',
        isUser: false,
        personId: 'p',
        start: 120,
        end: 180,
        translations: const []),
  ];

  ServerConversation gapRow() => ServerConversation(
        id: 'conv-local',
        createdAt: _start,
        startedAt: _start,
        finishedAt: _start.add(const Duration(seconds: 180)),
        structured: Structured('Search hit', ''),
        transcriptSegments: gapLines,
      );

  ServerConversation gapHydrated() => gapRow().withAudio(
        [
          AudioFile(
              id: 'a',
              uid: 'uid',
              conversationId: 'conv-local',
              chunkTimestamps: const [],
              duration: 120,
              startedAt: _start)
        ],
        ConversationAudioInfo(
          duration: 180,
          capturedDuration: 120,
          spans: const [
            ConversationAudioSpan(fileId: 'a', wallOffset: 0, artifactOffset: 0, len: 60),
            ConversationAudioSpan(fileId: 'a', wallOffset: 120, artifactOffset: 60, len: 60),
          ],
        ),
      );

  Future<(FakeAudioPlayer, List<String>, Completer<ServerConversation?>, GlobalKey<NavigatorState>)>
      pumpSearchDetailPage(
    WidgetTester tester, {
    required ServerConversation initial,
    double? seekStart = 7.84,
    double? seekEnd = 15.36,
    Future<LocalConversationAudio> Function(ServerConversation)? findLocal,
    String? uid,
  }) async {
    SharedPreferences.setMockInitialValues({'has_first_conversation': true});
    await SharedPreferencesUtil.init();
    if (uid != null) SharedPreferencesUtil().uid = uid;
    final previousFind = LocalPlayback.find;
    LocalPlayback.find =
        findLocal ?? (conversation) async => conversation.hasAudio() ? _full() : LocalConversationAudio.none;
    addTearDown(() => LocalPlayback.find = previousFind);
    final player = FakeAudioPlayer()..install(tester);
    final log = captureSeekLog();
    final details = Completer<ServerConversation?>();
    final navKey = GlobalKey<NavigatorState>();
    final conversations = ConversationProvider(isSignedIn: () => false);
    final date = conversationLocalDayKey(initial.createdAt);
    conversations.conversations = [initial];
    conversations.groupedConversations = {
      date: [initial],
    };
    conversations.conversationDetailsFetcherOverride = (_) => details.future;
    final detail = ConversationDetailProvider();
    final apps = AppProvider();
    detail.setProviders(apps, conversations);
    addTearDown(() {
      detail.dispose();
      conversations.dispose();
      apps.dispose();
    });
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navKey,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MultiProvider(
          providers: [
            ChangeNotifierProvider<ConversationProvider>.value(value: conversations),
            ChangeNotifierProvider<ConversationDetailProvider>.value(value: detail),
            ChangeNotifierProvider<AppProvider>.value(value: apps),
            ChangeNotifierProvider(create: (_) => FolderProvider(foldersFetcher: () async => [])),
            ChangeNotifierProvider(create: (_) => ConnectivityProvider()),
            ChangeNotifierProvider(create: (_) => PeopleProvider()),
            ChangeNotifierProvider(
              create: (_) => IntegrationProvider(
                fetchStatus: (_) async => null,
                saveStatus: (_, __) async => false,
                deleteStatus: (_) async => false,
                persistPref: (_, __) async {},
              ),
            ),
          ],
          child: ConversationDetailPage(
            conversation: initial,
            initialTab: ConversationTab.transcript,
            initialSeekStart: seekStart,
            initialSeekEnd: seekEnd,
          ),
        ),
      ),
    );
    await tester.pump();
    return (player, log, details, navKey);
  }

  testWidgets('search auto-seek waits for the hydrated audio at 7.840 s and logs one ok', (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
    );
    await settle(tester);
    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty,
        reason: 'no seek while the detail read is still pending');

    details.complete(searchHydrated());
    await settle(tester);

    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('route=search'));
    expect(seeks.single, contains('wall=7.840'));
    expect(seeks.single, contains('result=ok'));
    expect(player.loads, 1);
    expect(player.seeks, [7]);
    expect(player.plays, 1);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('search auto-seek records only the hydrated ok at 7.840 s', (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
    );
    await settle(tester);
    details.complete(searchHydrated());
    await settle(tester);

    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('result=ok'));
    expect(player.loads, 1);
    expect(player.plays, 1);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('search auto-seek at 0.000 s also waits for hydration and logs one ok', (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 0,
      seekEnd: 7.84,
    );
    await settle(tester);
    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty,
        reason: 'no seek while the detail read is still pending');

    details.complete(searchHydrated());
    await settle(tester);

    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('route=search'));
    expect(seeks.single, contains('wall=0.000'));
    expect(seeks.single, contains('result=ok'));
    expect(player.loads, 1);
    expect(player.seeks, [0]);
    expect(player.plays, 1);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('search auto-seek on an already-audio row plays before the detail read and once after', (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchHydrated(),
      seekStart: 7.84,
      seekEnd: 15.36,
    );
    await settle(tester);
    final before = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(before, hasLength(1), reason: 'an already-audio row must start before the detail read lands');
    expect(before.single, contains('route=search'));
    expect(before.single, contains('wall=7.840'));
    expect(before.single, contains('strict=true'));
    expect(before.single, contains('result=ok'));
    expect(player.loads, 1);
    expect(player.seeks, [7]);
    expect(player.plays, 1);

    details.complete(searchHydrated());
    await settle(tester);

    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(player.loads, 1);
    expect(player.seeks, [7]);
    expect(player.plays, 1);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('search auto-seek plays immediately from complete phone audio and not again after the detail read',
      (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
      findLocal: (_) async => _full(),
    );
    await settle(tester);
    final before = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(before, hasLength(1), reason: 'full local coverage must not wait for the server detail');
    expect(before.single, contains('route=search'));
    expect(before.single, contains('wall=7.840'));
    expect(before.single, contains('strict=true'));
    expect(before.single, contains('result=ok'));
    expect(player.loads, 1);
    expect(player.seeks, [7]);
    expect(player.plays, 1);

    details.complete(searchRow());
    await settle(tester);

    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(player.loads, 1);
    expect(player.seeks, [7]);
    expect(player.plays, 1);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('a detail read that only adds the same 16 s server audio keeps the playing local search snippet',
      (tester) async {
    final leases = recordLocalLeases();
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
      uid: 'uid',
      findLocal: (_) async => full16(),
    );
    await settle(tester);
    final before = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(before, hasLength(1), reason: '$before');
    expect(before.single, contains('route=search'));
    expect(before.single, contains('wall=7.840'));
    expect(before.single, contains('result=ok'));
    expect(player.loads, 1);
    expect(player.seeks, [7]);
    expect(player.plays, 1);
    expect(player.disposes, 0);
    expect(leases.leased, hasLength(1));
    expect(leases.released, isEmpty);

    details.complete(searchHydrated16());
    await settle(tester);

    final after = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(after, hasLength(1), reason: 'the same 16 s recording must not be dropped or re-seeked: $after');
    expect(player.loads, 1, reason: 'the active local player must stay loaded');
    expect(player.seeks, [7]);
    expect(player.plays, 1);
    expect(player.disposes, 0, reason: 'the playing local player must not be dropped by the detail-only change');
    expect(player.ids, hasLength(1), reason: 'the same player instance stays loaded');
    expect(leases.leased, hasLength(1), reason: 'no second lease');
    expect(leases.released, isEmpty, reason: 'the lease is held until the reader leaves');
    stopCapturingSeekLog();

    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
    expect(
        leases.released,
        [
          [_wal16().id]
        ],
        reason: 'leaving the page releases exactly the recording it held');
    expect(player.disposes, 1);
  });

  for (final detailFirst in [true, false]) {
    testWidgets(
        'local 16 s audio and the same-server-audio detail landing together (${detailFirst ? 'detail' : 'local'} first): one player, no disposal',
        (tester) async {
      final leases = recordLocalLeases();
      final localAnswer = Completer<LocalConversationAudio>();
      final (player, log, details, _) = await pumpSearchDetailPage(
        tester,
        initial: searchRow(),
        seekStart: 7.84,
        seekEnd: 15.36,
        uid: 'uid',
        findLocal: (_) => localAnswer.future,
      );
      await settle(tester);
      expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty);

      // Same synchronized turn: no await between the two completions.
      if (detailFirst) {
        details.complete(searchHydrated16());
        localAnswer.complete(full16());
      } else {
        localAnswer.complete(full16());
        details.complete(searchHydrated16());
      }
      await settle(tester);

      final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
      expect(seeks, hasLength(1), reason: '$seeks');
      expect(seeks.single, contains('route=search'));
      expect(seeks.single, contains('wall=7.840'));
      expect(seeks.single, contains('result=ok'));
      expect(player.loads, 1);
      expect(player.seeks, [7]);
      expect(player.plays, 1);
      expect(player.disposes, 0);
      expect(player.ids, hasLength(1), reason: 'the same player instance stays loaded');
      expect(leases.leased, hasLength(1));
      expect(leases.released, isEmpty);
      stopCapturingSeekLog();

      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester);
      expect(leases.released, [
        [_wal16().id]
      ]);
      expect(player.disposes, 1);
    });
  }

  testWidgets('a failed detail read does not delay or replay complete phone audio', (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
      findLocal: (_) async => _full(),
    );
    await settle(tester);
    expect(log.where((l) => l.startsWith('[playback-seek]')), hasLength(1));

    details.completeError(StateError('offline'));
    await settle(tester);

    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('result=ok'));
    expect(player.loads, 1);
    expect(player.seeks, [7]);
    expect(player.plays, 1);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('a reader scroll while the detail read is pending cancels the auto-seek', (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
    );
    await settle(tester);
    final controller = tester.widget<ConversationBottomBar>(find.byType(ConversationBottomBar)).playbackController!;
    controller.readerMovedTo(searchLines.first);
    await tester.pump();

    details.complete(searchHydrated());
    await settle(tester);

    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty,
        reason: 'the reader moved first; the late auto-seek must not override it');
    expect(player.loads, 0);
    expect(player.plays, 0);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('search auto-seek keeps the known no-audio result after hydration settles', (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
    );
    await settle(tester);
    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty,
        reason: 'no seek while the detail read is still pending');

    details.complete(searchRow());
    await settle(tester);

    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('route=search'));
    expect(seeks.single, contains('wall=7.840'));
    expect(seeks.single, contains('result=no_audio'));
    expect(player.loads, 0);
    expect(player.plays, 0);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('search auto-seek still reports no audio when the detail read fails', (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
    );
    await settle(tester);
    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty,
        reason: 'no seek while the detail read is still pending');

    details.completeError(StateError('offline'));
    await settle(tester);

    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('route=search'));
    expect(seeks.single, contains('wall=7.840'));
    expect(seeks.single, contains('result=no_audio'));
    expect(player.loads, 0);
    expect(player.plays, 0);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('search auto-seek in a collapsed gap still reports unmappable after hydration', (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: gapRow(),
      seekStart: 90,
      seekEnd: 100,
      findLocal: (conversation) async => conversation.hasAudio()
          ? LocalConversationAudio.match(conversation, [_wal(0), _wal(120)], ownerUid: 'uid')
          : LocalConversationAudio.none,
    );
    await settle(tester);
    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty,
        reason: 'no seek while the detail read is still pending');

    details.complete(gapHydrated());
    await settle(tester);

    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('route=search'));
    expect(seeks.single, contains('wall=90.000'));
    expect(seeks.single, contains('result=unmappable'));
    expect(player.loads, 1);
    expect(player.plays, 0);
    expect(player.seeks, isEmpty);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('a covering route cancels the queued search auto-seek while the page stays mounted', (tester) async {
    final (player, log, details, navKey) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
    );
    await settle(tester);
    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty,
        reason: 'no seek while the detail read is still pending');

    unawaited(navKey.currentState!.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('cover')))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('cover'), findsOneWidget);
    expect(find.byType(ConversationDetailPage, skipOffstage: false), findsOneWidget,
        reason: 'the detail page is still mounted under the covering route');

    details.complete(searchHydrated());
    await settle(tester);

    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty, reason: 'no auto-play behind a covering route');
    expect(player.plays, 0);
    expect(player.seeks, isEmpty);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('pausing the app abandons the queued search auto-seek and resume does not play', (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
    );
    await settle(tester);
    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty,
        reason: 'no seek while the detail read is still pending');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    details.complete(searchHydrated());
    await settle(tester);
    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty, reason: 'no auto-play while paused');
    expect(player.plays, 0);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);

    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty,
        reason: 'the abandoned auto-seek must not revive on resume');
    expect(player.plays, 0);
    expect(player.seeks, isEmpty);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  for (final order in [
    'local-none-then-detail',
    'detail-then-local-none',
    'local-error-then-detail',
    'detail-then-local-error',
  ]) {
    testWidgets('search auto-seek resolves $order to one strict ok after hydration', (tester) async {
      final localProbe = Completer<LocalConversationAudio>();
      final (player, log, details, _) = await pumpSearchDetailPage(
        tester,
        initial: searchRow(),
        seekStart: 7.84,
        seekEnd: 15.36,
        findLocal: (_) => localProbe.future,
      );
      await settle(tester);
      expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty,
          reason: 'both the detail and the local probe are still pending');
      expect(player.plays, 0);

      if (order == 'local-none-then-detail') {
        localProbe.complete(LocalConversationAudio.none);
        details.complete(searchHydrated());
      } else if (order == 'detail-then-local-none') {
        details.complete(searchHydrated());
        localProbe.complete(LocalConversationAudio.none);
      } else if (order == 'local-error-then-detail') {
        localProbe.completeError(StateError('synthetic local probe failure'));
        details.complete(searchHydrated());
      } else {
        details.complete(searchHydrated());
        localProbe.completeError(StateError('synthetic local probe failure'));
      }
      await settle(tester);

      final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
      expect(seeks, hasLength(1), reason: '$seeks');
      expect(seeks.single, contains('route=search'));
      expect(seeks.single, contains('wall=7.840'));
      expect(seeks.single, contains('strict=true'));
      expect(seeks.single, contains('result=ok'));
      expect(player.loads, 1);
      expect(player.seeks, [7]);
      expect(player.plays, 1);
      stopCapturingSeekLog();
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester);
    });
  }

  testWidgets('a covering route opened and popped during the initial wait cancels the search auto-seek',
      (tester) async {
    final localProbe = Completer<LocalConversationAudio>();
    final (player, log, details, navKey) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
      findLocal: (_) => localProbe.future,
    );
    await settle(tester);
    localProbe.complete(LocalConversationAudio.none);
    await settle(tester);

    unawaited(navKey.currentState!.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('cover')))));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('cover'), findsOneWidget);
    expect(find.byType(ConversationDetailPage, skipOffstage: false), findsOneWidget,
        reason: 'the detail page stays mounted under the covering route');

    navKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    expect(find.text('cover'), findsNothing);

    details.complete(searchHydrated());
    await settle(tester);

    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty,
        reason: 'returning to the page must not revive the abandoned initial auto-seek');
    expect(player.plays, 0);
    expect(player.seeks, isEmpty);

    final controller = tester.widget<ConversationBottomBar>(find.byType(ConversationBottomBar)).playbackController!;
    controller.seek(0, play: true, strict: true);
    await settle(tester);
    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('route=play'));
    expect(seeks.single, contains('result=ok'));
    expect(player.seeks, [0]);
    expect(player.plays, 1);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('search auto-seek does not wait for the open-time local probe once the detail has audio', (tester) async {
    final openProbe = Completer<LocalConversationAudio>();
    var localReads = 0;
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
      findLocal: (_) {
        localReads++;
        return localReads == 1 ? openProbe.future : Future.value(LocalConversationAudio.none);
      },
    );
    await settle(tester);
    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty);

    details.complete(searchHydrated());
    await settle(tester);
    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('route=search'));
    expect(seeks.single, contains('wall=7.840'));
    expect(seeks.single, contains('strict=true'));
    expect(seeks.single, contains('result=ok'));
    expect(player.loads, 1);
    expect(player.seeks, [7]);
    expect(player.plays, 1);

    openProbe.complete(LocalConversationAudio.none);
    await settle(tester);
    expect(log.where((l) => l.startsWith('[playback-seek]')), hasLength(1));
    expect(player.seeks, [7]);
    expect(player.plays, 1);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('a detail page without an initial seek does not subscribe the bar playback probe', (tester) async {
    final (_, _, _, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: null,
      seekEnd: null,
      findLocal: (_) async => LocalConversationAudio.none,
    );
    await settle(tester);
    final bar = tester.widget<ConversationBottomBar>(find.byType(ConversationBottomBar));
    expect(bar.onPlayableAudioResolved, isNull);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('a user seek before hydration cancels the queued search auto-seek', (tester) async {
    final (player, log, details, _) = await pumpSearchDetailPage(
      tester,
      initial: searchRow(),
      seekStart: 7.84,
      seekEnd: 15.36,
    );
    await settle(tester);
    final controller = tester.widget<ConversationBottomBar>(find.byType(ConversationBottomBar)).playbackController!;
    controller.seek(0, play: true, strict: true);
    await settle(tester);
    final before = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(before, isNotEmpty, reason: 'the reader gesture ran on its own');
    expect(before.where((l) => l.contains('route=search')), isEmpty);

    details.complete(searchHydrated());
    await settle(tester);

    final landed = log.where((l) => l.contains('result=ok')).toList();
    expect(landed, hasLength(1),
        reason: 'only the reader gesture lands: ${log.where((l) => l.startsWith('[playback-seek]')).toList()}');
    expect(landed.single, contains('route=play'));
    expect(landed.single, contains('wall=0.000'));
    expect(log.where((l) => l.contains('route=search')), isEmpty,
        reason: 'late hydration must not run the cancelled search auto-seek');
    expect(player.seeks, [0]);
    expect(player.plays, 1);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });
}
