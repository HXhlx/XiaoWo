import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/services/wals/local_wal_sync.dart';
import 'package:omi/services/wals/wal.dart';
import 'package:omi/services/wals/wal_interfaces.dart';
import 'package:omi/utils/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Listener implements IWalSyncListener {
  @override
  void onWalUpdated() {}
  @override
  void onWalSynced(Wal wal, {ServerConversation? conversation}) {}
}

class _TestTimer implements Timer {
  _TestTimer(this.callback);
  final void Function(Timer) callback;
  @override
  bool isActive = true;
  @override
  int tick = 0;
  void fire() {
    tick++;
    callback(this);
  }

  @override
  void cancel() => isActive = false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory documents;
  setUp(() async {
    SharedPreferences.setMockInitialValues({'uid': 'owner-a'});
    await SharedPreferencesUtil.init();
    documents = await Directory.systemTemp.createTemp('wal_empty_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), (_) async => documents.path);
    Logger.instance.talker.cleanHistory();
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/path_provider'), null);
    await documents.delete(recursive: true);
  });

  test('an empty chunk boundary logs no noise (D-B6b-3)', () async {
    final timers = <_TestTimer>[];
    final sync = LocalWalSyncImpl(_Listener(), periodic: (_, callback) {
      final timer = _TestTimer(callback);
      timers.add(timer);
      return timer;
    }, persistWals: (_) async {});
    addTearDown(() async {
      await sync.stop();
      for (final timer in timers) {
        timer.cancel();
      }
    });
    sync.start();
    await sync.walReady;

    Logger.instance.talker.cleanHistory();
    // timers[0] is the 75 s chunk/scan boundary; the buffer never held a
    // single frame this session, so its _chunk() finds nothing to seal.
    timers[0].fire();
    await sync.testWalIoQuiescent;
    final messages = Logger.instance.talker.history.map((e) => '${e.message}').toList();
    // No WAL was produced and no empty-buffer noise was emitted. Real
    // frame-bearing ticks still run; this only proves the boundary is silent.
    expect(sync.testWals, hasLength(0), reason: 'no frames were captured, so nothing may seal');
    expect(messages.any((m) => m.contains('Frames are empty')), isFalse,
        reason: 'an ordinary empty boundary is not lost frames (D-B6b-3)');
  });
}
