// The backend catalog is the app's contract with the card's dropdown. The
// test reaches into `src/` to keep the two lists in lockstep.
// ignore_for_file: implementation_imports

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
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
}
