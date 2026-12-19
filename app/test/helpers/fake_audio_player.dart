import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Stands in for just_audio's native player. [loads] counts sources handed to the platform;
/// [canLoad] false fails every load the way AVPlayer reports an unreadable source.
class FakeAudioPlayer {
  int loads = 0;
  bool canLoad = true;

  /// When set, every platform `load` waits here before answering, the way a slow decoder does.
  Completer<void>? loadGate;
  final seeks = <int>[];
  int plays = 0;
  int disposes = 0;
  final ids = <String>[];
  final speeds = <double>[];
  MockStreamHandlerEventSink? events;
  MockStreamHandlerEventSink? data;

  void _emitReady() {
    data?.success({'playing': false, 'speed': 1.0});
    events?.success({
      'processingState': 3,
      'updateTime': DateTime.now().millisecondsSinceEpoch,
      'updatePosition': 0,
      'bufferedPosition': 0,
      'duration': 60000000,
      'icyMetadata': null,
      'currentIndex': null,
    });
  }

  void install(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('com.ryanheise.just_audio.methods'), (call) async {
      if (call.method == 'disposePlayer') disposes++;
      if (call.method != 'init') return <String, dynamic>{};
      final id = (call.arguments as Map)['id'] as String;
      ids.add(id);
      messenger.setMockMethodCallHandler(MethodChannel('com.ryanheise.just_audio.methods.$id'), (call) async {
        if (call.method == 'load') {
          loads++;
          await loadGate?.future;
          if (!canLoad) throw PlatformException(code: '-11800', message: 'The operation could not be completed');
          _emitReady();
          return <String, dynamic>{'duration': 60000000};
        }
        if (call.method == 'seek') {
          seeks.add(((call.arguments as Map)['position'] as int) ~/ 1000000);
        }
        if (call.method == 'play') plays++;
        if (call.method == 'dispose') disposes++;
        if (call.method == 'setSpeed') {
          speeds.add((call.arguments as Map)['speed'] as double);
        }
        return <String, dynamic>{};
      });
      for (final stream in ['events', 'data']) {
        messenger.setMockStreamHandler(
          EventChannel('com.ryanheise.just_audio.$stream.$id'),
          MockStreamHandler.inline(
            onListen: (_, sink) {
              if (stream == 'events') {
                events = sink;
              } else {
                data = sink;
              }
            },
          ),
        );
      }
      return null;
    });
  }
}
