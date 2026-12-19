import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/http/api/audio.dart';
import 'package:omi/backend/http/api_result.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart' show BleAudioCodec;
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/backend/schema/structured.dart';
import 'package:omi/backend/schema/transcript_segment.dart';
import 'package:omi/l10n/app_localizations.dart';
import 'package:omi/pages/conversation_detail/conversation_detail_provider.dart';
import 'package:omi/providers/conversation_provider.dart';
import 'package:omi/services/playback/local_conversation_audio.dart';
import 'package:omi/services/playback/local_playback.dart';
import 'package:omi/utils/audio/audio_timeline_mapper.dart';
import 'package:omi/utils/audio/conversation_playback_controller.dart';
import 'package:omi/services/wals/wal.dart';
import 'package:omi/utils/platform/platform_manager.dart';
import 'package:omi/widgets/conversation_bottom_bar.dart';

import '../helpers/fake_audio_player.dart';

final _start = DateTime.utc(2026, 11, 28, 9);

Wal _walFor(String conversationId, int offset) => Wal(
      timerStart: _start.millisecondsSinceEpoch ~/ 1000 + offset,
      codec: BleAudioCodec.opus,
      seconds: 60,
      status: WalStatus.synced,
      storage: WalStorage.disk,
      device: 'omi',
      filePath: 'audio_${conversationId}_$offset.bin',
      conversationId: conversationId,
      ownerUid: 'uid',
    );

LocalConversationAudio _fullFor(String conversationId) => LocalConversationAudio.match(
      ServerConversation(
        id: conversationId,
        createdAt: _start,
        startedAt: _start,
        finishedAt: _start.add(const Duration(minutes: 2)),
        structured: Structured('t', ''),
      ),
      [_walFor(conversationId, 0), _walFor(conversationId, 60)],
      ownerUid: 'uid',
    );

LocalConversationAudio _full() => _fullFor('conv-local');

ServerConversation _probeRow(String id) => ServerConversation(
      id: id,
      createdAt: _start,
      startedAt: _start,
      finishedAt: _start.add(const Duration(seconds: 16)),
      structured: Structured('Probe $id', ''),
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

LocalConversationAudio _full16() => LocalConversationAudio.match(_probeRow('conv-local'), [_wal16()], ownerUid: 'uid');

/// The same 16 s recording, added as server audio: a source change with nothing new to play.
ServerConversation _hydrated16({DateTime? startedAt, double capturedDuration = 16}) {
  final start = startedAt ?? _start;
  return ServerConversation(
    id: 'conv-local',
    createdAt: start,
    startedAt: start,
    finishedAt: start.add(const Duration(seconds: 16)),
    structured: Structured('Probe conv-local', ''),
  ).withAudio(
    [
      AudioFile(
          id: 'a', uid: 'uid', conversationId: 'conv-local', chunkTimestamps: const [], duration: 16, startedAt: start)
    ],
    ConversationAudioInfo(
      duration: 16,
      capturedDuration: capturedDuration,
      spans: const [ConversationAudioSpan(fileId: 'a', wallOffset: 0, artifactOffset: 0, len: 16)],
    ),
  );
}

void main() {
  setUp(PlatformManager.initializeForLocalHarness);

  Future<void> pumpBar(
    WidgetTester tester, {
    required bool serverAudio,
    required LocalConversationAudio local,
    required Future<ApiResult<AudioUrlsResponse>> Function(String) fetch,
    Future<LocalConversationAudio> Function()? localAnswer,
  }) async {
    final conversation = ServerConversation(
      id: 'conv-local',
      createdAt: _start,
      startedAt: _start,
      finishedAt: _start.add(const Duration(minutes: 2)),
      structured: Structured('An on-device call', ''),
      audioFiles: serverAudio
          ? [
              AudioFile(
                  id: 'a',
                  uid: 'uid',
                  conversationId: 'conv-local',
                  chunkTimestamps: const [],
                  duration: 120,
                  startedAt: _start)
            ]
          : const [],
    );
    final provider = ConversationDetailProvider()
      ..selectedDate = conversationLocalDayKey(conversation.createdAt)
      ..setCachedConversation(conversation);
    addTearDown(provider.dispose);
    final wav = File('${Directory.systemTemp.path}/omi-local-playback-test.wav');
    await tester.runAsync(() => wav.writeAsBytes(List.filled(44 + 3200, 0)));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ChangeNotifierProvider<ConversationDetailProvider>.value(
          value: provider,
          child: Scaffold(
            body: ConversationBottomBar(
              mode: ConversationBottomBarMode.detail,
              selectedTab: ConversationTab.transcript,
              onTabSelected: (_) {},
              onStopPressed: () {},
              conversation: conversation,
              fetchAudioUrls: fetch,
              findLocalAudio: (_) => localAnswer?.call() ?? Future.value(local),
              decodeLocalWal: (wal, dir) async => wav,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  /// Taps in the real zone: a stream source starts just_audio's process-wide loopback proxy, an
  /// HttpServer whose idle timer must not become a fake-clock timer left pending by the test.
  Future<void> tapInRealZone(WidgetTester tester, Finder finder) async {
    await tester.runAsync(() async {
      await tester.tap(finder);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump(const Duration(milliseconds: 30));
    }
  }

  testWidgets('a conversation with no server audio plays from the phone when the phone holds it all', (tester) async {
    final player = FakeAudioPlayer()..install(tester);
    var fetches = 0;
    await pumpBar(tester, serverAudio: false, local: _full(), fetch: (_) async {
      fetches++;
      return ApiSuccess(AudioUrlsResponse(files: []));
    });
    expect(find.bySemanticsLabel('Play'), findsOneWidget, reason: 'the player shows for local-only audio');
    await tapInRealZone(tester, find.bySemanticsLabel('Play'));
    await settle(tester);
    expect(fetches, 0, reason: 'local audio needs no server round trip');
    expect(player.loads, 1);
    expect(find.text('Audio Unavailable'), findsNothing);
    expect(find.text("Couldn't Load Audio"), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('local playback applies the remembered speed to its player', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    SharedPreferencesUtil().playbackSpeed = 2.0;
    expect(SharedPreferencesUtil().playbackSpeed, 2.0);
    final player = FakeAudioPlayer()..install(tester);
    await pumpBar(
      tester,
      serverAudio: false,
      local: _full(),
      fetch: (_) async => ApiSuccess(AudioUrlsResponse(files: [])),
    );

    await tapInRealZone(tester, find.bySemanticsLabel('Play'));
    await settle(tester);

    expect(player.loads, 1, reason: 'the phone audio should load on the local path');
    expect(player.speeds, contains(2.0));
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('partial local coverage plays from the server', (tester) async {
    FakeAudioPlayer().install(tester);
    var fetches = 0;
    await pumpBar(tester, serverAudio: true, local: LocalConversationAudio.partialMissingFile, fetch: (_) async {
      fetches++;
      return ApiSuccess(AudioUrlsResponse(files: []));
    });
    await tapInRealZone(tester, find.bySemanticsLabel('Play'));
    await settle(tester);
    expect(fetches, 1);
  });

  testWidgets('a local load that fails falls back to the server once', (tester) async {
    final player = FakeAudioPlayer()
      ..canLoad = false
      ..install(tester);
    var fetches = 0;
    await pumpBar(tester, serverAudio: true, local: _full(), fetch: (_) async {
      fetches++;
      return ApiSuccess(AudioUrlsResponse(files: []));
    });
    await tapInRealZone(tester, find.bySemanticsLabel('Play'));
    await settle(tester);
    expect(player.loads, 1, reason: 'the local playlist was tried first');
    expect(fetches, 1, reason: 'then the server');
    expect(find.text('Audio Unavailable'), findsOneWidget, reason: 'the server had nothing either');
  });

  testWidgets('phone-only audio with a file gone shows Audio unavailable instead of vanishing', (tester) async {
    FakeAudioPlayer().install(tester);
    var fetches = 0;
    await pumpBar(tester, serverAudio: false, local: LocalConversationAudio.partialMissingFile, fetch: (_) async {
      fetches++;
      return ApiSuccess(AudioUrlsResponse(files: []));
    });
    expect(find.text('Audio Unavailable'), findsOneWidget);
    await tapInRealZone(tester, find.byKey(const Key('detail_audio_retry')));
    await settle(tester);
    expect(find.text('Audio Unavailable'), findsOneWidget, reason: 'Try Again says so again');
    expect(fetches, 0);
  });

  testWidgets('phone-only retry stays available after the last matching WAL disappears', (tester) async {
    var coverage = LocalConversationAudio.partialMissingFile;
    var probes = 0;
    await pumpBar(tester,
        serverAudio: false,
        local: coverage,
        localAnswer: () async {
          probes++;
          return coverage;
        },
        fetch: (_) => throw StateError('phone-only playback contacted the server'));
    expect(find.text('Audio Unavailable'), findsOneWidget);
    coverage = LocalConversationAudio.none;
    final retry = find.byKey(const Key('detail_audio_retry'));
    await tapInRealZone(tester, retry);
    await settle(tester);
    expect(probes, 2);
    expect(find.text('Audio Unavailable'), findsOneWidget);
    expect(retry.hitTestable(), findsOneWidget);
  });

  testWidgets('retry picks up phone-only coverage recovered after opening', (tester) async {
    final player = FakeAudioPlayer()..install(tester);
    var coverage = LocalConversationAudio.partialMissingFile;
    await pumpBar(tester,
        serverAudio: false,
        local: coverage,
        localAnswer: () async => coverage,
        fetch: (_) => throw StateError('phone-only playback contacted the server'));
    expect(find.text('Audio Unavailable'), findsOneWidget);
    coverage = _full();
    await tapInRealZone(tester, find.byKey(const Key('detail_audio_retry')));
    await settle(tester);
    expect(player.loads, 1);
    expect(find.text('Audio Unavailable'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('a tap before the open-time probe answers waits for it and plays locally', (tester) async {
    final player = FakeAudioPlayer()..install(tester);
    final answer = Completer<LocalConversationAudio>();
    var fetches = 0;
    await pumpBar(tester,
        serverAudio: true,
        local: _full(),
        localAnswer: () => answer.future,
        fetch: (_) async {
          fetches++;
          return ApiSuccess(AudioUrlsResponse(files: []));
        });
    await tapInRealZone(tester, find.bySemanticsLabel('Play'));
    answer.complete(_full());
    await settle(tester);
    expect(fetches, 0);
    expect(player.loads, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('no server audio and nothing on the phone: no player', (tester) async {
    FakeAudioPlayer().install(tester);
    await pumpBar(tester,
        serverAudio: false,
        local: LocalConversationAudio.none,
        fetch: (_) async => ApiSuccess(AudioUrlsResponse(files: [])));
    expect(find.bySemanticsLabel('Play'), findsNothing);
  });

  /// D-B14-1: the bar as the detail page mounts it, over a controller, with transcript lines.
  ConversationPlaybackController? tapController;
  bool _tapControllerDisposeRegistered = false;
  void Function(String?, {int? wrapWidth})? previousDebugPrint;

  void stopCapturingSeekLog() {
    if (previousDebugPrint != null) debugPrint = previousDebugPrint!;
    previousDebugPrint = null;
  }

  Future<ConversationPlaybackController> pumpTapBar(
    WidgetTester tester, {
    required ServerConversation conversation,
    required List<TranscriptSegment> segments,
    required Future<LocalConversationAudio> Function(ServerConversation)? localAnswer,
    required Future<ApiResult<AudioUrlsResponse>> Function(String) fetch,
    void Function(Future<void> Function(double start, double end, {String route}))? onSeek,
  }) async {
    final controller = tapController ??= ConversationPlaybackController();
    controller.updateSegments(segments);
    if (identical(controller, tapController) && !_tapControllerDisposeRegistered) {
      _tapControllerDisposeRegistered = true;
      addTearDown(controller.dispose);
    }
    final provider = ConversationDetailProvider()
      ..selectedDate = conversationLocalDayKey(conversation.createdAt)
      ..setCachedConversation(conversation);
    addTearDown(provider.dispose);
    final wav = File('${Directory.systemTemp.path}/omi-local-playback-test.wav');
    await tester.runAsync(() => wav.writeAsBytes(List.filled(44 + 3200, 0)));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ChangeNotifierProvider<ConversationDetailProvider>.value(
          value: provider,
          child: Scaffold(
            body: ConversationBottomBar(
              mode: ConversationBottomBarMode.detail,
              selectedTab: ConversationTab.transcript,
              onTabSelected: (_) {},
              onStopPressed: () {},
              conversation: conversation,
              playbackController: controller,
              onSeekFunctionReady: onSeek,
              fetchAudioUrls: fetch,
              findLocalAudio: localAnswer,
              decodeLocalWal: (wal, dir) async => wav,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return controller;
  }

  final lines = [
    for (var i = 0; i < 3; i++)
      TranscriptSegment(
          id: 'seg$i',
          text: 'line $i',
          speaker: 'SPEAKER_00',
          isUser: false,
          personId: 'p',
          start: 10.0 + i * 60,
          end: 20.0 + i * 60,
          translations: const []),
  ];

  /// The list row: no audio files, no playback stamp. The detail read brings both.
  ServerConversation rowConversation() => ServerConversation(
        id: 'conv-local',
        createdAt: _start,
        startedAt: _start,
        finishedAt: _start.add(const Duration(minutes: 3)),
        structured: Structured('An on-device call', ''),
        transcriptSegments: lines,
      );

  /// The merged conversation: one dense artifact, wall 0-60 s then a collapsed gap, 120-180 s.
  ServerConversation mergedConversation() => rowConversation().withAudio(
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
          spans: [
            const ConversationAudioSpan(fileId: 'a', wallOffset: 0, artifactOffset: 0, len: 60),
            const ConversationAudioSpan(fileId: 'a', wallOffset: 120, artifactOffset: 60, len: 60),
          ],
        ),
      );

  /// The phone held the list row's audio; once the detail read merged it, the server copy is the one
  /// that plays (the bar prefers a full local set, so the test takes it away with the swap).
  Future<LocalConversationAudio> findLocal(ServerConversation conversation) async =>
      conversation.audioFiles.isEmpty ? _full() : LocalConversationAudio.none;

  Future<ApiResult<AudioUrlsResponse>> mergedUrls(String _) async => ApiSuccess(
        AudioUrlsResponse(
          files: const [],
          conversationAudio: ConversationAudioUrlInfo(
            status: 'cached',
            signedUrl: 'https://example.test/merged.mp3',
            contentType: 'audio/mpeg',
            duration: 180,
            capturedDuration: 120,
            spans: const [
              ConversationAudioSpan(fileId: 'a', wallOffset: 0, artifactOffset: 0, len: 60),
              ConversationAudioSpan(fileId: 'a', wallOffset: 120, artifactOffset: 60, len: 60),
            ],
          ),
        ),
      );

  /// Collects debugPrint output; the test restores it before it ends (the framework checks).
  List<String> captureSeekLog() {
    final lines = <String>[];
    previousDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => lines.add(message ?? '');
    addTearDown(stopCapturingSeekLog);
    return lines;
  }

  /// Opens the list row, taps a line while its phone audio is still decoding, then hands the bar
  /// the detail read's merged conversation. Returns the log lines seen meanwhile.
  ConversationPlaybackController controllerOf(WidgetTester tester) =>
      tester.widget<ConversationBottomBar>(find.byType(ConversationBottomBar)).playbackController!;

  Future<(FakeAudioPlayer, List<String>)> tapThenSwap(
    WidgetTester tester, {
    required String route,
    required Future<void> Function(WidgetTester, Future<void> Function(double, double, {String route})) tap,
    Future<void> Function(WidgetTester, ConversationPlaybackController)? meanwhile,
  }) async {
    tapController = null;
    _tapControllerDisposeRegistered = false;
    final player = FakeAudioPlayer()..install(tester);
    final log = captureSeekLog();
    late Future<void> Function(double start, double end, {String route}) seekFn;
    Future<void> remount(ServerConversation conversation) => pumpTapBar(
          tester,
          conversation: conversation,
          segments: lines,
          localAnswer: findLocal,
          fetch: mergedUrls,
          onSeek: (fn) => seekFn = fn,
        );
    await remount(rowConversation());
    await settle(tester);
    player.loadGate = Completer<void>();
    // In the real zone: the local stream source starts just_audio's loopback proxy server.
    await tester.runAsync(() async {
      await tap(tester, (start, end, {String route = 'tile'}) => seekFn(start, end, route: route));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await settle(tester);
    expect(player.loads, 1, reason: 'the tap starts decoding the phone audio');
    // The detail read lands while that decode is in flight.
    await remount(mergedConversation());
    await tester.pump();
    log.add('SWAPPED');
    await meanwhile?.call(tester, controllerOf(tester));
    player.loadGate!.complete();
    await settle(tester);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
    return (player, log);
  }

  testWidgets('D-B14-1: a line tapped before the detail read plays once the merged audio is in (tile)', (tester) async {
    final (player, log) = await tapThenSwap(
      tester,
      route: 'tile',
      tap: (tester, seek) => seek(130, 140, route: 'tile'),
    );
    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: 'one line per tap: $seeks');
    expect(seeks.single, contains('route=tile'));
    expect(seeks.single, contains('wall=130.000'));
    expect(seeks.single, contains('result=ok'), reason: 'the first tap lands on the fresh source');
    expect(log.indexWhere((l) => l.contains('reason=source_changed')),
        lessThan(log.indexWhere((l) => l.contains('result=ok'))));
    expect(player.seeks, [70], reason: 'wall 130 s is 70 s into the merged artifact');
    expect(player.plays, 1);
    expect(find.text('Audio Unavailable'), findsNothing);
  });

  testWidgets('D-B14-1: the search auto-locate plays too and keeps its route', (tester) async {
    final (player, log) = await tapThenSwap(
      tester,
      route: 'search',
      tap: (tester, seek) => seek(10, 20, route: 'search'),
    );
    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('route=search'));
    expect(seeks.single, contains('result=ok'));
    expect(player.seeks, [10]);
    expect(player.plays, 1);
  });

  testWidgets('D-B14-1: Play pressed while the phone audio decodes plays after the source change', (tester) async {
    tapController = null;
    _tapControllerDisposeRegistered = false;
    final player = FakeAudioPlayer()..install(tester);
    final log = captureSeekLog();
    Future<void> remount(ServerConversation conversation) => pumpTapBar(
          tester,
          conversation: conversation,
          segments: lines,
          localAnswer: findLocal,
          fetch: mergedUrls,
          onSeek: (_) {},
        );
    await remount(rowConversation());
    await settle(tester);
    player.loadGate = Completer<void>();
    // The reader's point, then Play before any audio is loading: the press starts the load.
    controllerOf(tester).readerMovedTo(lines[2]);
    await tapInRealZone(tester, find.bySemanticsLabel('Play'));
    await settle(tester);
    expect(player.loads, 1);
    await remount(mergedConversation());
    await tester.pump();
    player.loadGate!.complete();
    await settle(tester);
    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('result=ok'));
    expect(player.seeks, [70]);
    expect(player.plays, 1);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  testWidgets('D-B14-1: a line tapped during the source change wins over the interrupted one', (tester) async {
    final (player, log) = await tapThenSwap(
      tester,
      route: 'tile',
      tap: (tester, seek) => seek(130, 140, route: 'tile'),
      meanwhile: (tester, controller) async {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        controllerOf(tester).seek(10, play: true, strict: true);
        await tester.pump();
      },
    );
    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    final landed = seeks.where((l) => l.contains('result=ok')).toList();
    expect(landed, hasLength(1), reason: 'only the newest intent lands: $seeks');
    expect(landed.single, contains('wall=10.000'));
    expect(player.seeks, [10]);
    expect(player.plays, 1);
  });

  testWidgets('D-B14-1: scrolling during the source change cancels the interrupted play', (tester) async {
    final (player, log) = await tapThenSwap(
      tester,
      route: 'tile',
      tap: (tester, seek) => seek(130, 140, route: 'tile'),
      meanwhile: (tester, controller) async {
        controller.readerMovedTo(lines[0]);
        await tester.pump();
      },
    );
    expect(log.where((l) => l.startsWith('[playback-seek]')), isEmpty, reason: 'no play, so no seek log');
    expect(player.plays, 0, reason: 'the reader scrolled: nothing starts on its own');
  });

  testWidgets('D-B14-1: a line in the collapsed gap stays unplayable after the source change', (tester) async {
    final (player, log) = await tapThenSwap(
      tester,
      route: 'tile',
      tap: (tester, seek) => seek(90, 100, route: 'tile'),
    );
    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(seeks, hasLength(1), reason: '$seeks');
    expect(seeks.single, contains('wall=90.000'));
    expect(seeks.single, contains('result=unmappable'));
    expect(player.plays, 0);
    expect(player.seeks, isEmpty);
  });

  testWidgets('a terminal search no-audio does not revive after the source change, while Play retries', (tester) async {
    tapController = null;
    _tapControllerDisposeRegistered = false;
    final player = FakeAudioPlayer()..install(tester);
    final log = captureSeekLog();
    late Future<void> Function(double start, double end, {String route}) seekFn;
    Future<void> remount(ServerConversation conversation) => pumpTapBar(
          tester,
          conversation: conversation,
          segments: lines,
          localAnswer: (_) async => LocalConversationAudio.none,
          fetch: mergedUrls,
          onSeek: (fn) => seekFn = fn,
        );
    await remount(rowConversation());
    await settle(tester);
    await tester.runAsync(() async {
      await seekFn(10, 20, route: 'search');
    });
    await settle(tester);
    final before = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(before, hasLength(1), reason: '$before');
    expect(before.single, contains('route=search'));
    expect(before.single, contains('result=no_audio'));
    expect(player.plays, 0);

    await remount(mergedConversation());
    await settle(tester);

    final after = log.where((l) => l.startsWith('[playback-seek]')).toList();
    expect(after, hasLength(1), reason: 'the terminal search intent must not resume on the new source: $after');
    expect(player.plays, 0);
    expect(player.seeks, isEmpty);

    await tapInRealZone(tester, find.bySemanticsLabel('Play'));
    await settle(tester);
    expect(player.plays, 1, reason: 'an explicit Play retry still works');
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  Future<void> pumpProbeBar(
    WidgetTester tester, {
    required ServerConversation conversation,
    required Future<LocalConversationAudio> Function(ServerConversation) findLocal,
    required ValueChanged<bool> onResolved,
  }) async {
    SharedPreferences.setMockInitialValues({'has_first_conversation': true});
    await SharedPreferencesUtil.init();
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ConversationBottomBar(
            key: const ValueKey('local_probe_bar'),
            mode: ConversationBottomBarMode.detail,
            selectedTab: ConversationTab.transcript,
            onTabSelected: (_) {},
            onStopPressed: () {},
            conversation: conversation,
            findLocalAudio: findLocal,
            onPlayableAudioResolved: onResolved,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('a late local-probe error after unmount does not call the old callback or throw', (tester) async {
    final probe = Completer<LocalConversationAudio>();
    final calls = <bool>[];
    await pumpProbeBar(
      tester,
      conversation: _probeRow('conv-probe-a'),
      findLocal: (_) => probe.future,
      onResolved: calls.add,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    probe.completeError(StateError('synthetic late local probe failure'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(calls, isEmpty, reason: 'an unmounted bar must not call its old callback');
  });

  testWidgets('an old local-probe error after a conversation switch does not resolve the new one', (tester) async {
    final probeA = Completer<LocalConversationAudio>();
    final probeB = Completer<LocalConversationAudio>();
    final calls = <bool>[];
    Future<LocalConversationAudio> findLocal(ServerConversation conversation) =>
        conversation.id == 'conv-probe-a' ? probeA.future : probeB.future;
    await pumpProbeBar(
      tester,
      conversation: _probeRow('conv-probe-a'),
      findLocal: findLocal,
      onResolved: calls.add,
    );
    await pumpProbeBar(
      tester,
      conversation: _probeRow('conv-probe-b'),
      findLocal: findLocal,
      onResolved: calls.add,
    );

    probeA.completeError(StateError('synthetic old local probe failure'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(calls, isEmpty, reason: 'A error must not resolve B while B is still pending');

    probeB.complete(_fullFor('conv-probe-b'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(calls, [true], reason: 'B resolves exactly once with its own complete local coverage');
  });

  testWidgets('a current local-probe error still reports unplayable once', (tester) async {
    final probe = Completer<LocalConversationAudio>();
    final calls = <bool>[];
    await pumpProbeBar(
      tester,
      conversation: _probeRow('conv-probe-a'),
      findLocal: (_) => probe.future,
      onResolved: calls.add,
    );

    probe.completeError(StateError('synthetic current local probe failure'));
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(calls, [false], reason: 'a current generation failure still notifies the page');
  });

  testWidgets('D-B14-1: an intent created during the source change is not resumed twice', (tester) async {
    tapController = null;
    _tapControllerDisposeRegistered = false;
    final player = FakeAudioPlayer()..install(tester);
    final log = captureSeekLog();
    late Future<void> Function(double start, double end, {String route}) seekFn;
    Future<void> remount(ServerConversation conversation) => pumpTapBar(
          tester,
          conversation: conversation,
          segments: lines,
          localAnswer: findLocal,
          fetch: mergedUrls,
          onSeek: (fn) => seekFn = fn,
        );
    await remount(rowConversation());
    await settle(tester);
    player.loadGate = Completer<void>();
    await tester.runAsync(() async {
      await seekFn(130, 140, route: 'tile');
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await settle(tester);
    expect(player.loads, 1);

    // The newer intent lands after the source-change snapshot, before the bar's post-frame resume.
    tester.binding.addPostFrameCallback((_) {
      controllerOf(tester).seek(10, play: true, strict: true);
    });
    await remount(mergedConversation());
    player.loadGate!.complete();
    await settle(tester);

    final seeks = log.where((l) => l.startsWith('[playback-seek]')).toList();
    final landed = seeks.where((l) => l.contains('result=ok')).toList();
    expect(landed, hasLength(1), reason: 'only the newest intent lands: $seeks');
    expect(seeks.where((l) => l.contains('result=aborted')), isEmpty, reason: 'no aborted duplicate: $seeks');
    expect(landed.single, contains('wall=10.000'));
    expect(landed.single, contains('strict=true'));
    expect(player.seeks, [10]);
    expect(player.plays, 1);
    stopCapturingSeekLog();
    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
  });

  Future<void> useUid(String uid) async {
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();
    SharedPreferencesUtil().uid = uid;
  }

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

  Future<FakeAudioPlayer> pumpPlayingLocal16(WidgetTester tester) async {
    tapController = null;
    _tapControllerDisposeRegistered = false;
    final player = FakeAudioPlayer()..install(tester);
    await pumpTapBar(
      tester,
      conversation: _probeRow('conv-local'),
      segments: lines,
      localAnswer: (_) async => _full16(),
      fetch: mergedUrls,
      onSeek: (_) {},
    );
    await settle(tester);
    await tapInRealZone(tester, find.bySemanticsLabel('Play'));
    await settle(tester);
    expect(player.loads, 1);
    expect(player.plays, 1);
    expect(player.disposes, 0);
    return player;
  }

  Future<void> remountLocal16Test(WidgetTester tester, ServerConversation conversation) => pumpTapBar(
        tester,
        conversation: conversation,
        segments: lines,
        localAnswer: (_) async => _full16(),
        fetch: mergedUrls,
        onSeek: (_) {},
      );

  testWidgets('a detail-only source change keeps the playing 16 s local recording and its lease', (tester) async {
    final leases = recordLocalLeases();
    await useUid('uid');
    final player = await pumpPlayingLocal16(tester);
    expect(leases.leased, [
      [_wal16().id]
    ]);
    expect(leases.released, isEmpty);

    await remountLocal16Test(tester, _hydrated16());
    await settle(tester);

    expect(player.loads, 1, reason: 'the active local player stays loaded');
    expect(player.seeks, isEmpty);
    expect(player.plays, 1);
    expect(player.disposes, 0, reason: 'a detail-only change must not drop the playing local player');
    expect(player.ids, hasLength(1), reason: 'the same player instance stays loaded');
    expect(leases.leased, hasLength(1), reason: 'no second lease');
    expect(leases.released, isEmpty, reason: 'lease held until the bar leaves');

    await tester.pumpWidget(const SizedBox.shrink());
    await settle(tester);
    expect(leases.released, [
      [_wal16().id]
    ]);
    expect(player.disposes, 1);
  });

  Future<void> expectLocalReleasedAfter(WidgetTester tester, Future<void> Function() change) async {
    final leases = recordLocalLeases();
    await useUid('uid');
    final player = await pumpPlayingLocal16(tester);
    expect(leases.released, isEmpty);

    await change();
    await settle(tester);

    expect(player.loads, 1, reason: 'no automatic reload without a pending play');
    expect(player.plays, 1, reason: 'the old playback only; no silent new play');
    expect(player.disposes, 1, reason: 'the stale local player must be released');
    expect(player.ids, hasLength(1), reason: 'no replacement player is created');
    expect(leases.released, [
      [_wal16().id]
    ]);
  }

  testWidgets('an account change releases the playing local recording before detail metadata lands', (tester) async {
    await expectLocalReleasedAfter(tester, () async {
      SharedPreferencesUtil().uid = 'other-owner';
      await remountLocal16Test(tester, _hydrated16());
    });
  });

  testWidgets('a shifted timeline releases the playing local recording', (tester) async {
    await expectLocalReleasedAfter(
      tester,
      () => remountLocal16Test(tester, _hydrated16(startedAt: _start.add(const Duration(seconds: 40)))),
    );
  });

  testWidgets('a captured-duration drift releases the playing local recording', (tester) async {
    await expectLocalReleasedAfter(tester, () => remountLocal16Test(tester, _hydrated16(capturedDuration: 64)));
  });
}
