import 'dart:async';
import 'dart:convert';

import 'package:flutter_edge_ai/flutter_edge_ai.dart' show CancelToken;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:omi/backend/http/api/provider_settings.dart';
import 'package:omi/local_backend/local_llm_models.dart' show LocalLlmDownloadCancelled;
import 'package:omi/local_backend/model_bootstrap.dart';
import 'package:omi/local_backend/on_device_models.dart' as models;

/// Fake `/v1/provider/model` endpoint. Records every report body so a test can
/// pin the wire fields (the selected model, the size) without a network.
ProviderApi _reportApi(
  List<Map<String, dynamic>> reports, {
  bool Function()? activated,
  int status = 200,
  void Function()? onReport,
}) =>
    ProviderApi(
      send: (method, path, body) async {
        expect(method, 'PUT');
        expect(path, 'v1/provider/model');
        reports.add(jsonDecode(body) as Map<String, dynamic>);
        onReport?.call();
        if (status != 200) return http.Response('{"detail":"boom"}', status);
        return http.Response(jsonEncode({'status': 'ok', 'activated': activated?.call() ?? true}), 200);
      },
    );

void main() {
  test('only the local LLM card follows the model the user picked', () {
    // Without a pick the card takes the registry's default (the 0.8B Edge
    // model); every other card's model is fixed by its catalog entry.
    expect(
      ModelBootstrap.modelForChannel('local-llm', const {}),
      'edge-llama-qwen3.5-0.8b-q4_k_m',
    );
    expect(
      ModelBootstrap.modelForChannel(
        'local-llm',
        const {'local-llm': 'cactus-qwen3.5-2b-int4'},
      ),
      'cactus-qwen3.5-2b-int4',
    );
    // A stale id falls back to the default rather than downloading nothing.
    expect(
      ModelBootstrap.modelForChannel(
        'local-llm',
        const {'local-llm': 'qwen3-0.6b-q4_k_m'},
      ),
      'edge-llama-qwen3.5-0.8b-q4_k_m',
    );
    expect(ModelBootstrap.modelForChannel('local-whisper', const {}), isNull);
  });

  group('on-demand download and activation', () {
    test('fetches only the channels the caller names (no hidden batch)', () async {
      final reports = <Map<String, dynamic>>[];
      final probed = <String>[];
      final downloaded = <String>[];
      final ready = <String>{};
      final bootstrap = ModelBootstrap(
        ready: (id, model) async {
          probed.add(id);
          return ready.contains(id);
        },
        download: (id, model, onProgress) async {
          downloaded.add(id);
          ready.add(id);
          return 34274052;
        },
      );
      await bootstrap.ensure(['local-diar'], apiClient: _reportApi(reports));
      // The caller asked for one channel; nothing else is probed, downloaded
      // or reported. 按需入口 owns the list — there is no implicit "all routed
      // models" pass behind it. (local-diar is probed once before and once to
      // confirm the finished download.)
      expect(probed, everyElement('local-diar'));
      expect(probed, isNotEmpty);
      expect(downloaded, ['local-diar']);
      expect(reports, [
        {'id': 'local-diar', 'sizeBytes': 34274052}
      ]);
    });

    test('local-embed downloads on demand (B7 D-B7-3)', () async {
      final reports = <Map<String, dynamic>>[];
      final ready = <String>{};
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready.contains(id),
        download: (id, model, onProgress) async {
          ready.add(id);
          return 102517333;
        },
      );
      await bootstrap.ensure(['local-embed'], apiClient: _reportApi(reports));
      expect(reports, [
        {'id': 'local-embed', 'sizeBytes': 102517333}
      ]);
    });

    test('downloads the picked Cactus model and reports it by name', () async {
      final reports = <Map<String, dynamic>>[];
      final downloads = <String>[];
      var ready = false;
      final progress = <double>[];
      late final ModelBootstrap bootstrap;
      bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          downloads.add('$id:${model ?? ''}');
          expect(bootstrap.current.value, 'local-llm');
          onProgress(0.5);
          ready = true;
          return 654429752;
        },
      );
      await bootstrap.ensure(
        ['local-llm'],
        modelByChannel: const {'local-llm': 'cactus-qwen3.5-0.8b-int4'},
        apiClient: _reportApi(reports),
        onProgress: progress.add,
      );
      expect(downloads, ['local-llm:cactus-qwen3.5-0.8b-int4']);
      expect(reports, [
        {'id': 'local-llm', 'sizeBytes': 654429752, 'model': 'cactus-qwen3.5-0.8b-int4'}
      ]);
      // The verified-complete tick is the last one, right before the report.
      expect(progress, [0.5, 1]);
      expect(bootstrap.current.value, isNull);
      expect(bootstrap.fraction.value, 0);
    });

    test('non-LLM downloads keep the bare wire body without a model field', () async {
      final reports = <Map<String, dynamic>>[];
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          expect(model, isNull);
          ready = true;
          return 34274052;
        },
      );
      await bootstrap.ensure(['local-diar'], apiClient: _reportApi(reports));
      expect(reports, [
        {'id': 'local-diar', 'sizeBytes': 34274052}
      ]);
    });

    test('an already downloaded model skips the network but still registers', () async {
      final reports = <Map<String, dynamic>>[];
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => true,
        download: (id, model, onProgress) async => fail('already on disk; must not download'),
      );
      await bootstrap.ensure(
        ['local-llm'],
        modelByChannel: const {'local-llm': 'cactus-qwen3.5-2b-int4'},
        apiClient: _reportApi(reports),
      );
      expect(reports, [
        {'id': 'local-llm', 'sizeBytes': greaterThan(0), 'model': 'cactus-qwen3.5-2b-int4'}
      ]);
    });

    test('a negative activation report fails and retries only the report', () async {
      final reports = <Map<String, dynamic>>[];
      var activated = false;
      var downloads = 0;
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          downloads++;
          ready = true;
          return 1234;
        },
      );
      final api = _reportApi(reports, activated: () => activated);
      await expectLater(bootstrap.ensure(['local-llm'], apiClient: api), throwsStateError);
      expect(downloads, 1);
      expect(bootstrap.current.value, isNull);

      activated = true;
      await bootstrap.ensure(['local-llm'], apiClient: api);
      expect(downloads, 1, reason: 'files are on disk; retry only re-reports');
      expect(reports, hasLength(2));
      // The retry skips the download, so it reports the registry model's size.
      expect(reports.last, {
        'id': 'local-llm',
        'sizeBytes': greaterThan(0),
        'model': 'edge-llama-qwen3.5-0.8b-q4_k_m',
      });
    });

    test('a failed download releases the queue and can be retried', () async {
      final reports = <Map<String, dynamic>>[];
      var attempts = 0;
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          attempts++;
          if (attempts == 1) throw StateError('mirror refused');
          ready = true;
          return 77;
        },
      );
      final api = _reportApi(reports);
      await expectLater(bootstrap.ensure(['local-whisper'], apiClient: api), throwsStateError);
      expect(reports, isEmpty);
      expect(bootstrap.current.value, isNull);
      await bootstrap.ensure(['local-whisper'], apiClient: api);
      expect(attempts, 2);
      expect(reports, [
        {'id': 'local-whisper', 'sizeBytes': 77}
      ]);
    });

    test('a completed download whose files are still missing fails', () async {
      final reports = <Map<String, dynamic>>[];
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => false,
        download: (id, model, onProgress) async => 99,
      );
      await expectLater(bootstrap.ensure(['local-whisper'], apiClient: _reportApi(reports)), throwsStateError);
      expect(reports, isEmpty);
    });

    test('an HTTP error from the report fails and releases the queue', () async {
      final reports = <Map<String, dynamic>>[];
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          ready = true;
          return 5;
        },
      );
      await expectLater(
        bootstrap.ensure(['local-whisper'], apiClient: _reportApi(reports, status: 400)),
        throwsA(isA<ProviderApiException>()),
      );
      expect(bootstrap.current.value, isNull);
      await bootstrap.ensure(['local-whisper'], apiClient: _reportApi(reports));
      expect(reports, hasLength(2));
    });
  });

  group('queue', () {
    test('a repeated identical request joins the one in flight and finishes', () async {
      final reports = <Map<String, dynamic>>[];
      final gate = Completer<void>();
      var downloads = 0;
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          downloads++;
          await gate.future;
          ready = true;
          return 42;
        },
      );
      final api = _reportApi(reports);
      final first = bootstrap.ensure(['local-llm'], apiClient: api);
      final second = bootstrap.ensure(['local-llm'], apiClient: api);
      expect(second, same(first));
      gate.complete();
      // A job that waited on itself would never finish; bound it so a
      // regression fails here instead of hanging the suite.
      await Future.wait([first, second]).timeout(const Duration(seconds: 5));
      expect(downloads, 1);
      expect(reports, hasLength(1));
      expect(bootstrap.current.value, isNull);
    });

    test('a caller joining a running job still receives progress', () async {
      final gate = Completer<void>();
      var ready = false;
      void Function(double)? tick;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          tick = onProgress;
          await gate.future;
          ready = true;
          return 42;
        },
      );
      final api = _reportApi([]);
      final seenFirst = <double>[];
      final seenSecond = <double>[];
      final first = bootstrap.ensure(['local-whisper'], apiClient: api, onProgress: seenFirst.add);
      final second = bootstrap.ensure(['local-whisper'], apiClient: api, onProgress: seenSecond.add);
      await Future<void>.delayed(Duration.zero);
      tick!(0.4);
      expect(seenFirst, [0.4]);
      expect(seenSecond, isNotEmpty, reason: 'a late joiner must not sit at 0');
      expect(seenSecond.last, 0.4);
      gate.complete();
      await Future.wait([first, second]).timeout(const Duration(seconds: 5));
    });

    test('a different request waits its turn and never borrows the first result', () async {
      final reports = <Map<String, dynamic>>[];
      final gate = Completer<void>();
      final started = <String>[];
      final ready = <String>{};
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready.contains(id),
        download: (id, model, onProgress) async {
          started.add(id);
          if (id == 'local-whisper') await gate.future;
          ready.add(id);
          return id == 'local-whisper' ? 10 : 20;
        },
      );
      final api = _reportApi(reports);
      final first = bootstrap.ensure(['local-whisper'], apiClient: api);
      final second = bootstrap.ensure(['local-diar'], apiClient: api);
      await Future<void>.delayed(Duration.zero);
      expect(started, ['local-whisper'], reason: 'second request must wait');
      gate.complete();
      await Future.wait([first, second]).timeout(const Duration(seconds: 5));
      expect(started, ['local-whisper', 'local-diar']);
      expect(reports, [
        {'id': 'local-whisper', 'sizeBytes': 10},
        {'id': 'local-diar', 'sizeBytes': 20},
      ]);
    });

    test('a queued request still runs after the one ahead fails', () async {
      final reports = <Map<String, dynamic>>[];
      final ready = <String>{};
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready.contains(id),
        download: (id, model, onProgress) async {
          if (id == 'local-whisper') throw StateError('offline');
          ready.add(id);
          return 20;
        },
      );
      final api = _reportApi(reports);
      final first = bootstrap.ensure(['local-whisper'], apiClient: api);
      final second = bootstrap.ensure(['local-diar'], apiClient: api);
      await expectLater(first.timeout(const Duration(seconds: 5)), throwsStateError);
      await second.timeout(const Duration(seconds: 5));
      expect(reports, [
        {'id': 'local-diar', 'sizeBytes': 20}
      ]);
    });
  });

  group('safety rails', () {
    test('SenseVoice holds uploads only while its download runs', () async {
      expect(models.SenseVoiceDownload.inProgress, isFalse);
      var seenInProgress = false;
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          seenInProgress = models.SenseVoiceDownload.inProgress;
          ready = true;
          return 239549435;
        },
      );
      await bootstrap.ensure(['local-sensevoice'], apiClient: _reportApi([]));
      expect(seenInProgress, isTrue);
      expect(models.SenseVoiceDownload.inProgress, isFalse);
    });

    test('isReady probes the exact registry model of local-llm', () async {
      final probes = <String>[];
      final bootstrap = ModelBootstrap(
        ready: (id, model) async {
          probes.add('$id:${model ?? ''}');
          return true;
        },
        download: (id, model, onProgress) async => 0,
      );
      expect(await bootstrap.isReady('local-llm', model: 'cactus-qwen3.5-0.8b-int4'), isTrue);
      expect(await bootstrap.isReady('local-llm'), isTrue);
      expect(await bootstrap.isReady('local-diar'), isTrue);
      expect(probes, [
        'local-llm:cactus-qwen3.5-0.8b-int4',
        'local-llm:edge-llama-qwen3.5-0.8b-q4_k_m',
        'local-diar:',
      ]);
    });

    test('an empty request does nothing', () async {
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => fail('empty request must not probe'),
        download: (id, model, onProgress) async => fail('empty request must not download'),
      );
      await bootstrap.ensure(const []);
    });
  });

  group('cancellation', () {
    test('a token cancelled before start does nothing', () async {
      final token = CancelToken()..cancel('test');
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => fail('cancelled round must not probe'),
        download: (id, model, onProgress) async => fail('cancelled round must not download'),
      );
      final reports = <Map<String, dynamic>>[];
      await expectLater(
        bootstrap.ensure(['local-llm'], apiClient: _reportApi(reports), cancelToken: token),
        throwsA(isA<LocalLlmDownloadCancelled>()),
      );
      expect(reports, isEmpty);
    });

    test('a queued job cancelled while waiting never starts', () async {
      final reports = <Map<String, dynamic>>[];
      final gate = Completer<void>();
      final started = <String>[];
      final ready = <String>{};
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready.contains(id),
        download: (id, model, onProgress) async {
          started.add(id);
          if (id == 'local-whisper') await gate.future;
          ready.add(id);
          return 10;
        },
      );
      final api = _reportApi(reports);
      final first = bootstrap.ensure(['local-whisper'], apiClient: api);
      final token = CancelToken();
      final second = bootstrap.ensure(['local-diar'], apiClient: api, cancelToken: token);
      await Future<void>.delayed(Duration.zero);
      token.cancel('user');
      gate.complete();
      await first.timeout(const Duration(seconds: 5));
      await expectLater(second.timeout(const Duration(seconds: 5)), throwsA(isA<LocalLlmDownloadCancelled>()));
      expect(started, ['local-whisper']);
      expect(reports, [
        {'id': 'local-whisper', 'sizeBytes': 10}
      ]);
    });

    test('cancelling mid-download blocks the late success and its activation', () async {
      final reports = <Map<String, dynamic>>[];
      final gate = Completer<void>();
      final started = Completer<void>();
      var ready = false;
      final token = CancelToken();
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          onProgress(0.3);
          started.complete();
          await gate.future;
          ready = true;
          onProgress(1);
          return 654429752;
        },
      );
      final seen = <double>[];
      final future = bootstrap.ensure(
        ['local-llm'],
        modelByChannel: const {'local-llm': 'cactus-qwen3.5-0.8b-int4'},
        apiClient: _reportApi(reports),
        onProgress: seen.add,
        cancelToken: token,
      );
      await started.future;
      token.cancel('user');
      gate.complete();
      await expectLater(future.timeout(const Duration(seconds: 5)), throwsA(isA<LocalLlmDownloadCancelled>()));
      // No activation report, and no progress forwarded after the cancel.
      expect(reports, isEmpty);
      expect(seen, [0.3]);
      expect(bootstrap.current.value, isNull);
      expect(bootstrap.fraction.value, 0);
    });

    test('a cancelled round can be retried with a fresh token', () async {
      final reports = <Map<String, dynamic>>[];
      final firstToken = CancelToken()..cancel('first');
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          ready = true;
          return 77;
        },
      );
      final api = _reportApi(reports);
      await expectLater(
        bootstrap.ensure(['local-whisper'], apiClient: api, cancelToken: firstToken),
        throwsA(isA<LocalLlmDownloadCancelled>()),
      );
      await bootstrap.ensure(['local-whisper'], apiClient: api, cancelToken: CancelToken());
      expect(reports, [
        {'id': 'local-whisper', 'sizeBytes': 77}
      ]);
    });

    test('cancelling one token does not touch another caller', () async {
      final reports = <Map<String, dynamic>>[];
      final gate = Completer<void>();
      final started = Completer<void>();
      final ready = <String>{};
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready.contains(id),
        download: (id, model, onProgress) async {
          if (id == 'local-whisper') {
            started.complete();
            await gate.future;
          }
          ready.add(id);
          return id == 'local-whisper' ? 10 : 20;
        },
      );
      final api = _reportApi(reports);
      final tokenA = CancelToken();
      final tokenB = CancelToken();
      final jobA = bootstrap.ensure(['local-whisper'], apiClient: api, cancelToken: tokenA);
      final jobB = bootstrap.ensure(['local-diar'], apiClient: api, cancelToken: tokenB);
      await started.future;
      tokenA.cancel('A');
      gate.complete();
      await expectLater(jobA.timeout(const Duration(seconds: 5)), throwsA(isA<LocalLlmDownloadCancelled>()));
      await jobB.timeout(const Duration(seconds: 5));
      expect(reports, [
        {'id': 'local-diar', 'sizeBytes': 20}
      ]);
      expect(tokenB.isCancelled, isFalse);
    });

    test('a token request does not join a tokenless job in flight', () async {
      final reports = <Map<String, dynamic>>[];
      final gate = Completer<void>();
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          await gate.future;
          ready = true;
          return 42;
        },
      );
      final api = _reportApi(reports);
      final first = bootstrap.ensure(['local-whisper'], apiClient: api);
      final second = bootstrap.ensure(['local-whisper'], apiClient: api, cancelToken: CancelToken());
      expect(second, isNot(same(first)));
      gate.complete();
      await Future.wait([first, second]).timeout(const Duration(seconds: 5));
      // Same files, but the second round is its own job and reports itself.
      expect(reports, hasLength(2));
    });

    test('a cancel during the report keeps the registration', () async {
      final reports = <Map<String, dynamic>>[];
      var ready = false;
      final token = CancelToken();
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          ready = true;
          return 77;
        },
      );
      // The PUT left before the cancel: the registration stands, the round ends
      // normally, and nothing deletes the model info.
      await bootstrap.ensure(
        ['local-whisper'],
        apiClient: _reportApi(reports, onReport: () => token.cancel('user')),
        cancelToken: token,
      );
      expect(reports, hasLength(1));
      expect(bootstrap.current.value, isNull);
    });

    test('two tokens for the same request are separate jobs', () async {
      final reports = <Map<String, dynamic>>[];
      final gate = Completer<void>();
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          await gate.future;
          ready = true;
          return 42;
        },
      );
      final api = _reportApi(reports);
      final tokenA = CancelToken();
      final tokenB = CancelToken();
      final jobA = bootstrap.ensure(['local-whisper'], apiClient: api, cancelToken: tokenA);
      final jobB = bootstrap.ensure(['local-whisper'], apiClient: api, cancelToken: tokenB);
      expect(jobB, isNot(same(jobA)));
      tokenA.cancel('A');
      gate.complete();
      await expectLater(jobA.timeout(const Duration(seconds: 5)), throwsA(isA<LocalLlmDownloadCancelled>()));
      await jobB.timeout(const Duration(seconds: 5));
      expect(reports, hasLength(1));
    });

    test('local-llm emits exactly one verified 1 before the report', () async {
      final events = <String>[];
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          onProgress(0.4);
          ready = true;
          return 10;
        },
      );
      await bootstrap.ensure(
        ['local-llm'],
        apiClient: _reportApi([], onReport: () => events.add('report')),
        onProgress: (p) => events.add('p$p'),
      );
      expect(events, ['p0.4', 'p1.0', 'report']);
    });

    test('an already downloaded local-llm still emits the one verified 1', () async {
      final events = <String>[];
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => true,
        download: (id, model, onProgress) async => fail('already on disk'),
      );
      await bootstrap.ensure(
        ['local-llm'],
        apiClient: _reportApi([], onReport: () => events.add('report')),
        onProgress: (p) => events.add('p$p'),
      );
      expect(events, ['p1.0', 'report']);
    });

    test('a raw 1 followed by a failure never reaches the host or the report', () async {
      final reports = <Map<String, dynamic>>[];
      final events = <double>[];
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          // The SDK fires 1 once the byte count is known, before the checksum
          // or extraction prove the weights usable.
          onProgress(1);
          throw StateError('mirror refused');
        },
      );
      await expectLater(
        bootstrap.ensure(['local-llm'], apiClient: _reportApi(reports), onProgress: events.add),
        throwsStateError,
      );
      expect(events, isEmpty, reason: 'an unverified 1 must not drop the cancel invitation');
      expect(reports, isEmpty);
    });

    test('other channels still forward their own 1', () async {
      final events = <double>[];
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          onProgress(1);
          ready = true;
          return 10;
        },
      );
      await bootstrap.ensure(['local-diar'], apiClient: _reportApi([]), onProgress: events.add);
      expect(events, [1]);
    });

    test('a download that already reached 1 is not ticked twice', () async {
      final events = <String>[];
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          onProgress(1);
          ready = true;
          return 10;
        },
      );
      await bootstrap.ensure(
        ['local-llm'],
        apiClient: _reportApi([]),
        onProgress: (p) => events.add('p$p'),
      );
      expect(events, ['p1.0']);
    });

    test('a cancel inside the verified-1 callback stops the report', () async {
      final reports = <Map<String, dynamic>>[];
      final token = CancelToken();
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          ready = true;
          return 10;
        },
      );
      await expectLater(
        bootstrap.ensure(
          ['local-llm'],
          apiClient: _reportApi(reports),
          onProgress: (p) {
            if (p == 1) token.cancel('user');
          },
          cancelToken: token,
        ),
        throwsA(isA<LocalLlmDownloadCancelled>()),
      );
      expect(reports, isEmpty);
    });

    test('other channels never invent a verified 1', () async {
      final events = <double>[];
      var ready = false;
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready,
        download: (id, model, onProgress) async {
          onProgress(0.5);
          ready = true;
          return 10;
        },
      );
      await bootstrap.ensure(['local-diar'], apiClient: _reportApi([]), onProgress: events.add);
      expect(events, [0.5]);
    });

    test('a queued subscriber never receives the running job progress', () async {
      final gate = Completer<void>();
      final started = Completer<void>();
      final ready = <String>{};
      final bootstrap = ModelBootstrap(
        ready: (id, model) async => ready.contains(id),
        download: (id, model, onProgress) async {
          if (id == 'local-whisper') {
            onProgress(0.7);
            started.complete();
            await gate.future;
            ready.add(id);
            return 10;
          }
          onProgress(0.2);
          ready.add(id);
          return 20;
        },
      );
      final api = _reportApi([]);
      final seenA = <double>[];
      final seenB = <double>[];
      final jobA = bootstrap.ensure(['local-whisper'], apiClient: api, onProgress: seenA.add);
      await started.future;
      final jobB = bootstrap.ensure(['local-diar'], apiClient: api, onProgress: seenB.add);
      await Future<void>.delayed(Duration.zero);
      expect(seenA, [0.7]);
      expect(seenB, isEmpty, reason: 'a queued job must not inherit the running fraction');
      gate.complete();
      await Future.wait([jobA, jobB]).timeout(const Duration(seconds: 5));
      expect(seenB, [0.2]);
    });
  });
}
