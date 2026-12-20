// The backend catalog is the app's contract with the card's dropdown. The
// test reaches into `src/` to keep the two lists in lockstep.
// ignore_for_file: implementation_imports

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart' show CancelToken;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:flutter_backend/embedded.dart';
import 'package:flutter_backend/src/provider_catalog.dart';
import 'package:omi/local_backend/local_llm_backends.dart';
import 'package:omi/local_backend/local_llm_models.dart';

/// Points path_provider at a temp dir so the Cactus model directory is
/// writable inside the test.
class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.root);

  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;

  @override
  Future<String?> getApplicationSupportPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;
}

Uint8List _zip(Map<String, List<int>> members) {
  final archive = Archive();
  for (final entry in members.entries) {
    archive.addFile(ArchiveFile(entry.key, entry.value.length, entry.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

/// Local fake for an abortable download: sends one chunk, then finishes only
/// after the request's `abortTrigger` (or [gate]) fires. No network involved.
class _StallClient extends http.BaseClient {
  final List<Uri> sends = [];
  final Completer<void> gate = Completer<void>();
  final Completer<void> firstChunk = Completer<void>();
  bool sawAbortTrigger = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sends.add(request.url);
    final aborted = request is http.Abortable ? request.abortTrigger : null;
    sawAbortTrigger = aborted != null;
    final controller = StreamController<List<int>>();
    var closed = false;
    void finish() {
      if (closed) return;
      closed = true;
      controller.close();
    }

    aborted?.then((_) {
      if (closed) return;
      closed = true;
      controller.addError(http.RequestAbortedException(request.url));
      controller.close();
    });
    controller.onListen = () {
      controller.add([1, 2, 3]);
      if (!firstChunk.isCompleted) firstChunk.complete();
      gate.future.then((_) {
        if (closed) return;
        controller.add([4]);
        finish();
      });
    };
    return http.StreamedResponse(controller.stream, 200, contentLength: 4);
  }
}

class _SendClient extends http.BaseClient {
  _SendClient(this.handler);
  final Future<http.StreamedResponse> Function(http.BaseRequest request) handler;
  final List<Uri> sends = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sends.add(request.url);
    return handler(request);
  }
}

void main() {
  late Directory root;
  late PathProviderPlatform previousPaths;
  final cactusModel = localLlmModel('cactus-qwen3.5-0.8b-int4')!;

  setUp(() {
    root = Directory.systemTemp.createTempSync('local_llm_models_test');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(root.path);
  });

  tearDown(() {
    PathProviderPlatform.instance = previousPaths;
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  test('registry has four unique models in default order', () {
    expect(kLocalLlmModels, hasLength(4));
    expect(kLocalLlmModels.map((m) => m.id).toSet(), hasLength(4));
    expect(kLocalLlmModels.map((m) => m.slug).toSet(), hasLength(4));
    for (final m in kLocalLlmModels) {
      expect(m.sizeBytes, greaterThan(0));
      expect(m.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(m.mirrorUrls, isNotEmpty);
      expect(m.mirrorUrls.first, startsWith('https://hf-mirror.com/'));
      expect(m.mirrorUrls.last, startsWith('https://huggingface.co/'));
    }
    expect(kLocalLlmModels.map((m) => m.id).toList(), [
      'edge-llama-qwen3.5-0.8b-q4_k_m',
      'cactus-qwen3.5-0.8b-int4',
      'edge-llama-qwen3.5-2b-q4_k_m',
      'cactus-qwen3.5-2b-int4',
    ]);
    expect(kLocalLlmModels[0].engine, LocalLlmEngine.edgeLlama);
    expect(kLocalLlmModels[1].engine, LocalLlmEngine.cactus);
    expect(kLocalLlmModels[2].engine, LocalLlmEngine.edgeLlama);
    expect(kLocalLlmModels[3].engine, LocalLlmEngine.cactus);
  });

  test('every registry entry carries the context tier of its size', () {
    expect(kLocalLlmContextSmall, 4096);
    expect(kLocalLlmContextLarge, 8192);
    for (final m in kLocalLlmModels) {
      final expected = m.id.contains('2b') ? kLocalLlmContextLarge : kLocalLlmContextSmall;
      expect(m.contextSize, expected, reason: m.id);
    }
  });

  test('a backend is created with the window its model was sized for', () {
    for (final m in kLocalLlmModels) {
      final backend = createLocalLlmBackend(m);
      final window = switch (backend) {
        EdgeLlmBackend b => b.contextSize,
        CactusLlmBackend b => b.contextSize,
        _ => -1,
      };
      expect(window, m.contextSize, reason: m.id);
    }
  });

  test('localLlmModel matches exactly and rejects unknown ids', () {
    expect(localLlmModel('cactus-qwen3.5-2b-int4')?.sizeBytes, 1327893436);
    expect(localLlmModel('qwen3-0.6b-q4_k_m'), isNull);
    expect(localLlmModel('edge-llama-qwen3.5-0.8b-q4_k_m'.substring(1)), isNull);
    expect(localLlmModel(''), isNull);
    expect(localLlmModel(null), isNull);
    expect(localLlmModelOrFallback('nope').id, kLocalLlmModels.first.id);
    expect(localLlmModelOrFallback(null).id, kLocalLlmModels.first.id);
  });

  test('catalog local-llm list matches the registry in order', () {
    final card = kProviderCatalog.firstWhere((d) => d.id == 'local-llm');
    expect(card.label, '本地 LLM (端侧)');
    expect(card.requiresModel, isTrue);
    expect(card.discoverable, isFalse);
    expect(card.staticModels['llm'], kLocalLlmModels.map((m) => m.id).toList());
  });

  test('a cactus model is ready once its directory holds a file', () async {
    const id = 'cactus-qwen3.5-0.8b-int4';
    expect(await isLocalLlmModelDownloaded(id), isFalse);

    final dir = await cactusModelDir('qwen3.5-0.8b');
    await dir.create(recursive: true);
    await File('${dir.path}/layer_0.weights').writeAsBytes([1, 2, 3]);
    expect(await isLocalLlmModelDownloaded(id), isTrue);

    await deleteLocalLlmModel(id);
    expect(await isLocalLlmModelDownloaded(id), isFalse);
  });

  test('an unknown id is never ready and never throws', () async {
    expect(await isLocalLlmModelDownloaded('nope'), isFalse);
    expect(await isLocalLlmModelDownloaded(null), isFalse);
    // Deleting an unknown id is a no-op, not an error.
    await deleteLocalLlmModel('nope');
  });

  test('a missing engine degrades to "not downloaded" instead of throwing', () async {
    // The Edge engine's plugin is not registered in a unit test: the ready
    // check must answer false rather than fail the cards page.
    expect(
      await isLocalLlmModelDownloaded('edge-llama-qwen3.5-0.8b-q4_k_m'),
      isFalse,
    );
  });

  test('the cactus download extracts the archive and verifies the checksum', () async {
    final zip = _zip({
      'layer_0.weights': [1, 2, 3, 4],
      'chat_template.jinja2': [5, 6],
    });
    final model = LocalLlmModel(
      id: 'cactus-test-int4',
      engine: LocalLlmEngine.cactus,
      contextSize: kLocalLlmContextSmall,
      sizeBytes: zip.length,
      sha256: sha256.convert(zip).toString(),
      slug: 'cactus-test',
      mirrorUrls: const ['https://example.invalid/qwen-int4.zip'],
    );
    final client = MockClient((request) async {
      expect(request.url.toString(), 'https://example.invalid/qwen-int4.zip');
      return http.Response.bytes(zip, 200);
    });

    final progress = <double>[];
    final bytes = await downloadLocalLlmModelEntry(
      model,
      onProgress: progress.add,
      client: client,
    );
    expect(bytes, zip.length);
    expect(progress, isNotEmpty);
    expect(progress.last, 1);

    final dir = await cactusModelDir('cactus-test');
    expect(
      File('${dir.path}/layer_0.weights').readAsBytesSync(),
      [1, 2, 3, 4],
    );
    expect(
      File('${dir.path}/chat_template.jinja2').readAsBytesSync(),
      [5, 6],
    );

    await deleteLocalLlmModelEntry(model);
    expect(dir.existsSync(), isFalse);
  });

  test('a download whose bytes do not match the checksum fails', () async {
    final zip = _zip({
      'layer_0.weights': [1, 2, 3, 4],
    });
    final model = LocalLlmModel(
      id: 'cactus-test-int4',
      engine: LocalLlmEngine.cactus,
      contextSize: kLocalLlmContextSmall,
      sizeBytes: zip.length,
      sha256: sha256.convert(List<int>.filled(32, 0)).toString(),
      slug: 'cactus-test-bad',
      mirrorUrls: const ['https://example.invalid/qwen-int4.zip'],
    );
    final client = MockClient((request) async => http.Response.bytes(zip, 200));

    await expectLater(
      downloadLocalLlmModelEntry(model, onProgress: (_) {}, client: client),
      throwsA(isA<LlmException>()),
    );
    // The half-written directory is gone: the next attempt starts clean.
    expect((await cactusModelDir('cactus-test-bad')).existsSync(), isFalse);
  });

  Future<Directory> seedCactusModel() async {
    final dir = await cactusModelDir(cactusModel.slug);
    await dir.create(recursive: true);
    await File('${dir.path}/layer_0.weights').writeAsBytes([1, 2, 3, 4]);
    return dir;
  }

  test('a cactus init failure keeps files, reports a fixed error, and retries', () async {
    final dir = await seedCactusModel();
    var initCalls = 0;
    final backend = CactusLlmBackend(
      cactusModel,
      initContext: (path, contextSize) async {
        initCalls++;
        expect(path, dir.path);
        expect(contextSize, cactusModel.contextSize);
        return (null, 'synthetic SDK detail at $path (模型已清理,请重新下载)');
      },
    );
    final initFailed = throwsA(
      isA<LlmException>().having((e) => e.message, 'message', 'on-device llm init failed'),
    );
    final calls = <Future<Object?> Function()>[
      () => backend.complete([
            {'role': 'user', 'content': 'probe'}
          ]),
      () => backend.stream([
            {'role': 'user', 'content': 'probe'}
          ]).toList(),
    ];
    for (var i = 0; i < calls.length; i++) {
      await expectLater(calls[i](), initFailed);
      expect(initCalls, i + 1);
      expect(File('${dir.path}/layer_0.weights').readAsBytesSync(), [1, 2, 3, 4]);
      expect(await isLocalLlmModelDownloaded(cactusModel.id), isTrue);
    }
  });

  test('a missing cactus model fails as not downloaded without calling init', () async {
    final dir = await cactusModelDir(cactusModel.slug);
    final backend = CactusLlmBackend(
      cactusModel,
      initContext: (path, contextSize) async => throw StateError('init should not run'),
    );
    await expectLater(
      backend.complete([
        {'role': 'user', 'content': 'probe'}
      ]),
      throwsA(isA<LlmException>().having((e) => e.message, 'message', contains('not downloaded'))),
    );
    expect(await dir.exists(), isFalse);
  });

  test('a long escaped reply fits the enlarged cactus response buffer', () {
    const unit = '合成验证回答：这一段只用于检查长回复的转义与缓冲，不含任何真实用户内容。\n'
        '字段示例为 "name":"example"、路径 C:\\temp\\note 与换行后的说明。\n';
    // Verified Qwen3.5 tokenizer counts 736 tokens, and the 1-token <|im_end|> stop stays <= 768.
    final reply = unit * 16;
    final payloadBytes = utf8.encode(jsonEncode({'response': reply})).length;
    final backend = CactusLlmBackend(cactusModel);
    int bufferBytes(int multiplier) {
      final scaled = backend.maxTokens * multiplier;
      return scaled > 2048 ? scaled : 2048;
    }

    bool fits(int bufferSize) => payloadBytes < bufferSize;
    expect(payloadBytes, greaterThan(3072));
    expect(fits(bufferBytes(4)), isFalse);
    expect(fits(bufferBytes(CactusLlmBackend.responseBufferMultiplier)), isTrue);
  });

  group('cancellation', () {
    LocalLlmModel modelWith(String slug, List<String> mirrors, List<int> body) => LocalLlmModel(
          id: 'cactus-$slug',
          engine: LocalLlmEngine.cactus,
          contextSize: kLocalLlmContextSmall,
          sizeBytes: body.length,
          sha256: sha256.convert(body).toString(),
          slug: slug,
          mirrorUrls: mirrors,
        );

    test('a token cancelled before the first byte sends no request', () async {
      final model = modelWith('cancel-pre', ['https://example.invalid/a.zip', 'https://example.invalid/b.zip'], [1, 2]);
      final client = _StallClient();
      final token = CancelToken()..cancel('test');
      await expectLater(
        downloadLocalLlmModelEntry(model, onProgress: (_) {}, client: client, cancelToken: token),
        throwsA(isA<LocalLlmDownloadCancelled>()),
      );
      expect(client.sends, isEmpty);
      expect((await cactusModelDir('cancel-pre')).existsSync(), isFalse);
    });

    test('cancelling mid-stream aborts the request and never tries the next mirror', () async {
      final model = modelWith(
        'cancel-mid',
        ['https://example.invalid/first.zip', 'https://example.invalid/second.zip'],
        [1, 2, 3, 4],
      );
      final client = _StallClient();
      final token = CancelToken();
      final progress = <double>[];
      final future = downloadLocalLlmModelEntry(
        model,
        onProgress: progress.add,
        client: client,
        cancelToken: token,
      );
      await client.firstChunk.future;
      token.cancel('user');
      await expectLater(future.timeout(const Duration(seconds: 5)), throwsA(isA<LocalLlmDownloadCancelled>()));
      expect(client.sawAbortTrigger, isTrue, reason: 'the request must be abortable');
      expect(client.sends.map((u) => u.toString()), ['https://example.invalid/first.zip']);
      expect(progress, isNot(contains(1)));
      expect((await cactusModelDir('cancel-mid')).existsSync(), isFalse);
      // The partial zip is cleaned up; only extracted weights would remain.
      expect(
        root.listSync().where((e) => e.path.contains('llm-cancel-mid-')),
        isEmpty,
      );
    });

    test('cancelling mid-stream keeps an existing install intact', () async {
      final model = modelWith('cancel-keep', ['https://example.invalid/first.zip'], [1, 2, 3, 4]);
      final dir = await cactusModelDir('cancel-keep');
      await dir.create(recursive: true);
      final kept = File('${dir.path}/layer_0.weights');
      await kept.writeAsBytes([9, 9, 9]);
      final client = _StallClient();
      final token = CancelToken();
      final future = downloadLocalLlmModelEntry(model, onProgress: (_) {}, client: client, cancelToken: token);
      await client.firstChunk.future;
      token.cancel('user');
      await expectLater(future.timeout(const Duration(seconds: 5)), throwsA(isA<LocalLlmDownloadCancelled>()));
      expect(kept.existsSync(), isTrue);
      expect(kept.readAsBytesSync(), [9, 9, 9]);
    });

    test('an extraction failure leaves the existing install and no leftovers', () async {
      // Valid checksum over bytes that are not a zip: fetch succeeds, extract
      // throws. The old files must survive and no staging dir may remain.
      final model = modelWith('cancel-extract-fail', ['https://example.invalid/bad.zip'], [1, 2, 3, 4]);
      final dir = await cactusModelDir('cancel-extract-fail');
      await dir.create(recursive: true);
      final kept = File('${dir.path}/layer_0.weights');
      await kept.writeAsBytes([9, 9, 9]);
      final client = MockClient((request) async => http.Response.bytes([1, 2, 3, 4], 200));
      await expectLater(
        downloadLocalLlmModelEntry(model, onProgress: (_) {}, client: client),
        throwsA(isA<LlmException>()),
      );
      expect(kept.readAsBytesSync(), [9, 9, 9]);
      final parent = dir.parent;
      expect(
          parent.listSync().where((e) => e.path.split('/').last.startsWith('.xiaowo-cancel-extract-fail.')), isEmpty);
    });

    test('a successful download swaps a complete staging dir over the old install', () async {
      final zip = _zip({
        'layer_0.weights': [5, 6, 7],
      });
      final model = modelWith('cancel-swap', ['https://example.invalid/ok.zip'], zip);
      final dir = await cactusModelDir('cancel-swap');
      await dir.create(recursive: true);
      final old = File('${dir.path}/old_only.bin');
      await old.writeAsBytes([9]);
      final client = MockClient((request) async => http.Response.bytes(zip, 200));

      final bytes = await downloadLocalLlmModelEntry(
        model,
        onProgress: (_) {},
        client: client,
        cancelToken: CancelToken(),
      );
      expect(bytes, model.sizeBytes);
      expect(File('${dir.path}/layer_0.weights').readAsBytesSync(), [5, 6, 7]);
      expect(old.existsSync(), isFalse);
      final parent = dir.parent;
      expect(parent.listSync().where((e) => e.path.split('/').last.startsWith('.xiaowo-cancel-swap.')), isEmpty);
    });

    test('a cancel mid-stream leaves an existing install and no staging leftovers', () async {
      final model = modelWith('cancel-keep-clean', ['https://example.invalid/first.zip'], [1, 2, 3, 4]);
      final dir = await cactusModelDir('cancel-keep-clean');
      await dir.create(recursive: true);
      final kept = File('${dir.path}/layer_0.weights');
      await kept.writeAsBytes([8, 8]);
      final client = _StallClient();
      final token = CancelToken();
      final future = downloadLocalLlmModelEntry(model, onProgress: (_) {}, client: client, cancelToken: token);
      await client.firstChunk.future;
      token.cancel('user');
      await expectLater(future.timeout(const Duration(seconds: 5)), throwsA(isA<LocalLlmDownloadCancelled>()));
      expect(kept.readAsBytesSync(), [8, 8]);
      expect(
          dir.parent.listSync().where((e) => e.path.split('/').last.startsWith('.xiaowo-cancel-keep-clean.')), isEmpty);
    });

    test('an interrupted swap recovers the complete backup before downloading', () async {
      final model = modelWith('cancel-recover', ['https://example.invalid/x.zip'], [1, 2]);
      final target = await cactusModelDir('cancel-recover');
      final backup = Directory('${target.parent.path}/.xiaowo-cancel-recover.old');
      await backup.create(recursive: true);
      await File('${backup.path}/layer_0.weights').writeAsBytes([7, 7]);
      final staging = Directory('${target.parent.path}/.xiaowo-cancel-recover.staging');
      await staging.create(recursive: true);
      await File('${staging.path}/junk.bin').writeAsBytes([1]);
      final client = MockClient((request) async => http.Response('boom', 500));

      await expectLater(
        downloadLocalLlmModelEntry(model, onProgress: (_) {}, client: client),
        throwsA(isA<LlmException>()),
      );
      // The original complete install wins over the interrupted attempt.
      expect(File('${target.path}/layer_0.weights').readAsBytesSync(), [7, 7]);
      expect(staging.existsSync(), isFalse);
      expect(backup.existsSync(), isFalse);
    });

    test('managed cleanup never touches another model directory', () async {
      final model = modelWith('cancel-scope', ['https://example.invalid/x.zip'], [1]);
      final root = (await cactusModelDir('cancel-scope')).parent;
      final other = Directory('${root.path}/other-model');
      await other.create(recursive: true);
      final kept = File('${other.path}/layer_0.weights');
      await kept.writeAsBytes([4, 4]);
      final client = MockClient((request) async => http.Response('boom', 500));
      await expectLater(
        downloadLocalLlmModelEntry(model, onProgress: (_) {}, client: client),
        throwsA(isA<LlmException>()),
      );
      expect(kept.readAsBytesSync(), [4, 4]);
    });

    test('an explicit delete removes the model and its managed working dirs', () async {
      final model = modelWith('cancel-delete', ['https://example.invalid/x.zip'], [1]);
      final target = await cactusModelDir('cancel-delete');
      await target.create(recursive: true);
      await File('${target.path}/layer_0.weights').writeAsBytes([1]);
      final staging = Directory('${target.parent.path}/.xiaowo-cancel-delete.staging');
      await staging.create(recursive: true);
      await File('${staging.path}/junk.bin').writeAsBytes([1]);
      final backup = Directory('${target.parent.path}/.xiaowo-cancel-delete.old');
      await backup.create(recursive: true);
      await File('${backup.path}/old.bin').writeAsBytes([1]);

      await deleteLocalLlmModelEntry(model);
      expect(target.existsSync(), isFalse);
      expect(staging.existsSync(), isFalse);
      expect(backup.existsSync(), isFalse);
    });

    test('a cancelled mirror failure never falls through to the next mirror', () async {
      final model = modelWith(
        'cancel-mirror-fail',
        ['https://example.invalid/first.zip', 'https://example.invalid/second.zip'],
        [1, 2],
      );
      final token = CancelToken();
      final client = _SendClient((request) async {
        token.cancel('user');
        return http.StreamedResponse(const Stream<List<int>>.empty(), 500);
      });
      await expectLater(
        downloadLocalLlmModelEntry(model, onProgress: (_) {}, client: client, cancelToken: token),
        throwsA(isA<LocalLlmDownloadCancelled>()),
      );
      expect(client.sends.map((u) => u.toString()), ['https://example.invalid/first.zip']);
    });

    test('an uncancelled token downloads and extracts like the tokenless path', () async {
      final zip = _zip({
        'layer_0.weights': [1, 2, 3, 4],
      });
      final model = modelWith('cancel-ok', ['https://example.invalid/ok.zip'], zip);
      final client = MockClient((request) async => http.Response.bytes(zip, 200));
      final progress = <double>[];
      final bytes = await downloadLocalLlmModelEntry(
        model,
        onProgress: progress.add,
        client: client,
        cancelToken: CancelToken(),
      );
      expect(bytes, model.sizeBytes);
      expect(progress.last, 1);
      final dir = await cactusModelDir('cancel-ok');
      expect(File('${dir.path}/layer_0.weights').readAsBytesSync(), [1, 2, 3, 4]);
    });
  });
}
