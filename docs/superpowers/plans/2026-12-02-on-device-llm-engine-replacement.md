# 端侧 LLM 适配层替换实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 用 Cactus 与 flutter_edge_ai 替换 `local-llm` 卡的 `llama_cpp_dart` 适配层,模型换代到 Qwen3.5 0.8B / 2B,卡片语义与 `LlmSurface` 契约不变。

**Architecture:** 一张 `local-llm` 卡,四个模型 id 按引擎前缀 (`edge-llama-` / `cactus-`) 分派。`OnDeviceLlmSurface` 变成只在两个 backend 之间路由的薄壳;模型下载、就绪判断、删除全部收口到新的 `local_llm_models.dart`。Edge AI 自带 GGUF 安装目录,Cactus 把 int4 zip 流式解压到 `<documents>/models/<slug>/`。二者都不再写 `<app support>/models/llm/`。

**Tech Stack:** Flutter 3.44+/Dart 3.12+、`flutter_edge_ai ^2.8.0`、`flutter_edge_ai_llama ^0.2.0`、`cactus 1.3.0`、`archive ^4.0.7`、`path_provider 2.1.5`。

**Spec:** `docs/superpowers/specs/2026-12-02-on-device-llm-engine-replacement-design.md`

> **后续更新（M21）：** 本计划中的 `contextSize = 2048` 是当时的默认值，现已被 `feat/m21-llm-context-budget` 取代：当前按模型档位分档，0.8B → `4096`、2B → `8192`，见 `app/lib/local_backend/local_llm_models.dart` 的 `kLocalLlmContextSmall` / `kLocalLlmContextLarge` 与 `local_llm_backends.dart`。本文件作为历史实现计划保留，原有步骤与数值不改写。

---

## 全局约束

- 工作目录是仓库根 `D:\project\audio\XiaoWo`。
- Flutter/Dart 不在 PATH。统一使用 `D:\tools\flutter\bin\flutter.bat`,Dart 用 `D:\tools\flutter\bin\dart.exe`。
- **不要**运行 `dart format`。本机 Dart 3.13 与仓库 short-style 冲突;格式化交给 pre-commit hook 或 `dart format --line-length 120 <files>`。
- 工作区当前有与本计划无关的改动(大量 `app/lib/l10n/*`、`app/android/app/build.gradle` 的应用名改动等)。**提交时只 `git add` 本任务列出的文件**,不要 `git add -A`。
- `app/android/app/libs/` 已不存在,`llama-cpp-dart.aar` 已在索引里删除。不要恢复。
- `local-llm` 必须保持 `requiresModel: true`、`discoverable: false`;模型未就绪时路由链跳过该卡,不报错。
- 每个 Task 结束跑该 Task 的验证命令,通过后提交一次。

## 文件清单

**新建**

- `app/lib/local_backend/local_llm_models.dart` — 模型注册表、下载、就绪、删除、旧文件清理、Edge 初始化与来源记忆。
- `app/lib/local_backend/local_llm_backends.dart` — `LocalLlmBackend` 接口 + Edge / Cactus 两个实现。
- `app/test/unit/local_backend/local_llm_models_test.dart`
- `app/test/unit/local_backend/local_llm_surface_test.dart`

**修改**

- `app/pubspec.yaml`
- `app/lib/local_backend/local_llm_surface.dart`(整文件重写)
- `app/lib/local_backend/on_device_models.dart`
- `app/lib/local_backend/model_bootstrap.dart`
- `app/lib/pages/settings/provider_cards_page.dart`
- `app/lib/local_backend/on_device_surfaces.dart`(仅注释)
- `app/lib/local_backend/embedded_backend.dart`(仅注释)
- `app/android/app/build.gradle`(删除旧 AAR 注释)
- `tools/flutter_backend/lib/src/provider_catalog.dart`
- `tools/flutter_backend/lib/src/router.dart`(仅注释)
- `tools/flutter_backend/test/provider_test.dart`
- `app/test/pages/settings/provider_cards_page_test.dart`
- `app/test/unit/local_backend/model_bootstrap_test.dart`
- `.trae/documents/on-device-third-party-adoption.md`
- `docs/test-plans/2026-12-01-on-device-real-device.md`

---

## Task 0: 验证门(阻塞,先做)

Spec 第 7 节的 7 个门是未知项。任何一门失败都改变实现范围。**不要跳过**。

- [ ] **Step 1: 16 KB 页对齐(门 1)**

`cactus` 是 Flutter FFI 插件,会把它的**全部传递插件**带进 APK,包括
`objectbox_flutter_libs`、`permission_handler`、`device_info_plus` 等——即使
Dart 侧只 import 了 `CactusContext`。所以必须检查 **APK 里每一个 `.so`** 的对齐,
不只 llama/cactus:

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat build apk --debug --flavor dev --target-platform android-arm64
Get-ChildItem build, android\app\build -Recurse -Filter *.so -ErrorAction SilentlyContinue |
  Select-Object Name, FullName
```

用 `llvm-readelf -l <so>` 或 Android NDK 的 `llvm-readelf` 检查每个 `LOAD`
段的 `Align` 是否 `0x4000`(16 KB)或至少 `0x1000`(4 KB,旧设备才放行)。
`libobjectbox*.so` 等无关 `.so` 不达标 → 用 Gradle `packagingOptions` 排除或
放弃 cactus 条目。列为目标的引擎不达标 → 删掉其两个条目(改
`provider_catalog.dart` 与 `kLocalLlmModels`)。两个都不满足 → 停止,回到
`llama_cpp_dart`。

- [ ] **Step 2: Qwen3.5 架构 + 思考开关(门 2)**

真机安装后,分别用两个引擎各生成一次,提示词 `你好`,确认输出非空。若输出为空且日志显示推理块吃满 token,把对应 backend 的 `maxTokens` 提到 `1536`;若模型根本加载失败,把该引擎的两个 GGUF 换成 `ggml-org/Qwen3.5-*` 或降到 Qwen3-1.7B,并更新 `kLocalLlmModels` 的 URL/尺寸。

- [ ] **Step 3: 2B 内存(门 3)**

在 4GB 与 6GB 机型各选一次 2B。进程被杀 → 从 catalog 与 `kLocalLlmModels` 删除两个 2B 条目,`staticModels` 只留 0.8B。

- [ ] **Step 4: Cactus zip 布局(门 4)**

在 PC 上下载一个 zip 的尾部并读中央目录,或在真机解压后 `adb shell ls <documents>/models/qwen3.5-0.8b`。若有一层包裹目录(如 `qwen3.5-0.8b/` 再套一层),在 `extractZipToDirectory` 里剥掉统一前缀。当前已知中央目录条目是 `layer_*.weights` 平铺,大概率不需要剥。

- [ ] **Step 5: `CactusContext` 私有路径(门 5)**

`flutter pub get` 后确认:

```powershell
Select-String -Path "$env:LOCALAPPDATA\Pub\Cache\hosted\pub.dev\cactus-1.3.0\lib\src\services\context.dart" -Pattern 'initContext|completionStream|freeContext'
Select-String -Path "$env:LOCALAPPDATA\Pub\Cache\hosted\pub.dev\cactus-1.3.0\lib\src\services\context.dart" -Pattern 'Supabase|Telemetry'
```

第二条无输出才可用。有输出 → 改用 `CactusLM` 并把 `Supabase`/`Telemetry` 的调用包起来,或锁更旧版本。

- [ ] **Step 6: 原生运行时构建(门 6)**

Task 1 完成后运行:

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat pub get
& D:\tools\flutter\bin\flutter.bat build apk --debug --flavor dev --target-platform android-arm64
```

失败信息里出现 `llamadart_native_runtimes` 或找不到 `libllama.so` → 检查 `app/pubspec.yaml` 的 `hooks.user_defines` 是否在顶层。

- [ ] **Step 7: 无残留 `libllama.so` 冲突(门 7)**

```powershell
Select-String -Path (Get-ChildItem -Recurse -Include *.dart,*.yaml,*.gradle | Select-Object -ExpandProperty FullName) -Pattern "llama_cpp_dart|qwen3-0.6b-q4_k_m|llama-cpp-dart" |
  Select-Object Path, LineNumber
Get-ChildItem app\build -Recurse -Filter libllama.so -ErrorAction SilentlyContinue |
  Select-Object Name, FullName
```

只应看到 `flutter_edge_ai_llama` / `llamadart` 带来的一份。两份 → 找出残留依赖。

---

## Task 1: 依赖与构建配置

**Files:**
- Modify: `app/pubspec.yaml`
- Modify: `app/android/app/build.gradle`

- [ ] **Step 1: 替换依赖**

`app/pubspec.yaml` 删除第 155 行:

```yaml
  llama_cpp_dart: 0.9.0-dev.12
```

替换为:

```yaml
  # On-device LLM engines for the `local-llm` card. Cactus is locked to the
  # exact version the FFI entry points were verified against; Edge AI is the
  # maintained successor of flutter_gemma and needs its llama.cpp backend.
  cactus: 1.3.0
  flutter_edge_ai: ^2.8.0
  flutter_edge_ai_llama: ^0.2.0
```

在文件末尾(`dependency_overrides` 之前或之后均可)加顶层 hooks 配置:

```yaml
hooks:
  user_defines:
    llamadart:
      llamadart_native_runtimes: [llama_cpp]
```

`flutter_edge_ai_llama` 依赖 `llamadart`,但 `user_defines` 不跨包传播,必须写在应用自己的 pubspec。

注意:`cactus` 的传递依赖里有 `objectbox_flutter_libs` 等 Flutter 插件。Dart
代码不会 import 它们,但 Flutter 的 GeneratedPluginRegistrant 会把它们的原生库
打进 APK。这属于包体积和 16 KB 对齐风险,已放进 Task 0 门 1;不要试图在 pub
里排除单个传递依赖。

- [ ] **Step 2: 删除 build.gradle 的旧 AAR 注释**

`app/android/app/build.gradle` `dependencies` 块末尾这段已失效,删除:

```gradle
    // llama.cpp for the `local-llm` card ships through llama_cpp_dart's
    // native-assets build hook (16 KB-aligned AAR bundled in the package).
    // Do NOT add the old android/app/libs AAR here: the hook already bundles
    // libllama.so et al for arm64, and a Gradle copy would double-package it.
```

不要改 `minSdkVersion`(保持 29)。

- [ ] **Step 3: 解析依赖**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat pub get
```

Expected: `Got dependencies!`,且 `app/pubspec.lock` 出现 `cactus: 1.3.0`、`flutter_edge_ai: 2.8.x`、`flutter_edge_ai_llama: 0.2.x`、`llamadart: 0.20.x`。

若报 `flutter_edge_ai requires Flutter >=3.44.0` 而本机满足(3.47.9),但 CI 是 3.44.5:确认 lock 的 `sdks.flutter` 不高于 `3.44.0` 且 `sdks.dart` 不高于 CI 的 Dart。超了就把 `app/pubspec.yaml` 的 `environment.sdk` 提到 CI 实际版本,并在 PR 说明。

- [ ] **Step 4: 提交**

**不要**把 `app/android/app/build.gradle` 放进这次提交:该文件已有与本计划无关的
未提交改动(应用名等)。只提交 pubspec 与 lock;build.gradle 的注释删除随工作区
留给用户。

```powershell
git add app/pubspec.yaml app/pubspec.lock
git commit -m "build(app): swap llama_cpp_dart for cactus and flutter_edge_ai"
```

如果 `build.gradle` 只有注释改动(没有应用名改动),再单独:

```powershell
git add app/android/app/build.gradle
git commit -m "build(android): drop the retired llama-cpp AAR note"
```

---

## Task 2: 模型注册表

**Files:**
- Create: `app/lib/local_backend/local_llm_models.dart`(先只写注册表 + `localLlmModel`)
- Create: `app/test/unit/local_backend/local_llm_models_test.dart`

- [ ] **Step 1: 先写失败的测试**

`app/test/unit/local_backend/local_llm_models_test.dart`:

```dart
import 'package:flutter_backend/src/provider_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/local_llm_models.dart';

void main() {
  test('registry has four unique models in default order', () {
    expect(kLocalLlmModels, hasLength(4));
    expect(kLocalLlmModels.map((m) => m.id).toSet(), hasLength(4));
    expect(kLocalLlmModels.map((m) => m.slug).toSet(), hasLength(4));
    for (final m in kLocalLlmModels) {
      expect(m.sizeBytes, greaterThan(0));
      expect(m.mirrorUrls, isNotEmpty);
      expect(m.mirrorUrls.first, startsWith('https://hf-mirror.com/'));
    }
    expect(kLocalLlmModels.first.id, 'edge-llama-qwen3.5-0.8b-q4_k_m');
    expect(kLocalLlmModels.map((m) => m.id).toList(), [
      'edge-llama-qwen3.5-0.8b-q4_k_m',
      'cactus-qwen3.5-0.8b-int4',
      'edge-llama-qwen3.5-2b-q4_k_m',
      'cactus-qwen3.5-2b-int4',
    ]);
    expect(kLocalLlmModels[0].engine, LocalLlmEngine.edgeLlama);
    expect(kLocalLlmModels[1].engine, LocalLlmEngine.cactus);
  });

  test('localLlmModel matches exactly and rejects unknown ids', () {
    expect(localLlmModel('cactus-qwen3.5-2b-int4')?.sizeBytes, 1327893436);
    expect(localLlmModel('qwen3-0.6b-q4_k_m'), isNull);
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
}
```

- [ ] **Step 2: 跑测试确认失败**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat test test/unit/local_backend/local_llm_models_test.dart
```

Expected: 编译失败,`local_llm_models.dart` 不存在。

- [ ] **Step 3: 写注册表**

`app/lib/local_backend/local_llm_models.dart`(内容见计划末尾「附录:注册表文件全文」,实现时照抄):

- [ ] **Step 4: 同步后端 catalog,让一致性测试转绿**

`tools/flutter_backend/lib/src/provider_catalog.dart` 第 171-186 行整段替换为:

```dart
  // On-device LLM: two engines (Cactus int4, Edge AI GGUF) at 0.8B and 2B.
  // The card is `requiresModel`, so it never activates (and never downloads)
  // unless the user picks it — old devices leave it unactivated and the chain
  // stays cloud-only, exactly the old behaviour.
  ProviderDescriptor(
    id: 'local-llm',
    label: '本地 LLM (端侧)',
    capabilities: {ProviderCapability.llm},
    staticModels: {
      'llm': [
        'edge-llama-qwen3.5-0.8b-q4_k_m',
        'cactus-qwen3.5-0.8b-int4',
        'edge-llama-qwen3.5-2b-q4_k_m',
        'cactus-qwen3.5-2b-int4',
      ],
    },
    discoverable: false,
    requiresKey: false,
    requiresModel: true,
  ),
```

- [ ] **Step 5: 跑测试**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat test test/unit/local_backend/local_llm_models_test.dart
& D:\tools\flutter\bin\flutter.bat analyze lib/local_backend/local_llm_models.dart test/unit/local_backend/local_llm_models_test.dart
```

Expected: `All tests passed!` 且 `No issues found!`。若 analyzer 报
`implementation_imports`,在测试文件顶部加 `// ignore_for_file: implementation_imports`。

- [ ] **Step 6: 提交**

```powershell
git add app/lib/local_backend/local_llm_models.dart app/test/unit/local_backend/local_llm_models_test.dart tools/flutter_backend/lib/src/provider_catalog.dart
git commit -m "feat: add local-llm model registry and list both engines"
```

---

## Task 3: 模型存储(就绪 / 下载 / 删除 / 旧文件)

**Files:**
- Modify: `app/lib/local_backend/local_llm_models.dart`

- [ ] **Step 1: 追加 Edge 初始化与来源记忆**

在 `local_llm_models.dart` 顶部补齐 import:

```dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';
import 'package:flutter_edge_ai_llama/flutter_edge_ai_llama.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'package:flutter_backend/embedded.dart';
```

在文件末尾追加:

```dart
Future<void>? _edgeInit;

/// Edge AI must be initialized before the first API call, including
/// `isModelInstalled`. Lazy: selecting a Cactus model never registers the
/// llama.cpp engine.
Future<void> ensureEdgeLlmInitialized() {
  final existing = _edgeInit;
  if (existing != null) return existing;
  final init = FlutterEdgeAi.initialize(
    inferenceEngines: const [LlamaEngineProvider()],
  );
  _edgeInit = init;
  // A failed init must not poison the session: the next call retries.
  unawaited(init.then<void>((_) {}, onError: (Object _) => _edgeInit = null));
  return init;
}

/// The mirror a model was actually installed from. Edge AI re-downloads when
/// the source URL differs, so activation must reuse the winning URL or
/// switching 0.8B <-> 2B would fetch the file again.
Future<File> _edgeSourceMemo() async {
  final docs = await getApplicationDocumentsDirectory();
  return File('${docs.path}/models/edge-sources.json');
}

Future<Map<String, String>> _readEdgeSources() async {
  try {
    final f = await _edgeSourceMemo();
    if (!await f.exists()) return {};
    final decoded = jsonDecode(await f.readAsString());
    if (decoded is! Map) return {};
    return {for (final e in decoded.entries) '${e.key}': '${e.value}'};
  } catch (_) {
    return {};
  }
}

Future<void> _rememberEdgeSource(LocalLlmModel m, String url) async {
  final sources = await _readEdgeSources();
  sources[m.id] = url;
  final f = await _edgeSourceMemo();
  await f.parent.create(recursive: true);
  await f.writeAsString(jsonEncode(sources), flush: true);
}

/// The URL activation should pass to `install()`. Falls back to the first
/// mirror when no download was recorded yet.
Future<String> edgeLlmSource(LocalLlmModel m) async =>
    (await _readEdgeSources())[m.id] ?? m.mirrorUrls.first;
```

- [ ] **Step 2: 追加就绪 / 下载 / 删除**

```dart
/// Cactus expects the model directory itself, the one holding the `.weights`
/// files.
Future<Directory> cactusModelDir(String slug) async {
  final docs = await getApplicationDocumentsDirectory();
  return Directory('${docs.path}/models/$slug');
}

/// Whether the card's selected model is usable right now. Never throws: the
/// cards page treats a failed probe as "not downloaded".
Future<bool> isLocalLlmModelDownloaded(String? id) async {
  final m = localLlmModel(id);
  if (m == null) return false;
  try {
    if (m.engine == LocalLlmEngine.edgeLlama) {
      await ensureEdgeLlmInitialized();
      return await FlutterEdgeAi.isModelInstalled(m.slug);
    }
    final dir = await cactusModelDir(m.slug);
    if (!await dir.exists()) return false;
    await for (final e in dir.list(recursive: true)) {
      if (e is File && await e.length() > 0) return true;
    }
    return false;
  } catch (_) {
    return false;
  }
}

/// Downloads (or re-activates) the selected model and returns its size in
/// bytes. This and [deleteLocalLlmModel] are the only entry points allowed to
/// touch either engine's model directory.
Future<int> downloadLocalLlmModel(
  String id, {
  required void Function(double) onProgress,
  http.Client? client,
}) async {
  final m = localLlmModel(id);
  if (m == null) throw ArgumentError('unknown on-device llm model: $id');
  if (m.engine == LocalLlmEngine.edgeLlama) {
    return _downloadEdge(m, onProgress);
  }
  final c = client ?? http.Client();
  try {
    return await _downloadCactus(m, onProgress, c);
  } finally {
    c.close();
  }
}

Future<int> _downloadEdge(LocalLlmModel m, void Function(double) onProgress) async {
  await ensureEdgeLlmInitialized();
  Object? lastErr;
  for (final url in m.mirrorUrls) {
    try {
      await FlutterEdgeAi.installModel(
        modelType: ModelType.qwen35,
        fileType: ModelFileType.gguf,
      )
          .fromNetwork(url, filename: m.slug, expectedSize: m.sizeBytes)
          .withProgress((p) => onProgress(p / 100))
          .install();
      await _rememberEdgeSource(m, url);
      return m.sizeBytes;
    } catch (e) {
      lastErr = e;
    }
  }
  throw LlmException('on-device llm download failed for ${m.id}: $lastErr');
}

Future<int> _downloadCactus(
  LocalLlmModel m,
  void Function(double) onProgress,
  http.Client client,
) async {
  final target = await cactusModelDir(m.slug);
  final tmpDir = await getTemporaryDirectory();
  final zip = File('${tmpDir.path}/llm-${m.slug}-${DateTime.now().millisecondsSinceEpoch}.zip');
  Object? lastErr;
  try {
    for (final url in m.mirrorUrls) {
      try {
        await _fetchToFile(client, url, zip, m.sizeBytes, onProgress);
        onProgress(1);
        if (await target.exists()) await target.delete(recursive: true);
        await target.create(recursive: true);
        await extractZipToDirectory(zip, target);
        return m.sizeBytes;
      } catch (e) {
        lastErr = e;
        if (await target.exists()) await target.delete(recursive: true);
      }
    }
  } finally {
    if (await zip.exists()) await zip.delete();
  }
  throw LlmException('on-device llm download failed for ${m.id}: $lastErr');
}

Future<void> _fetchToFile(
  http.Client client,
  String url,
  File dest,
  int expected,
  void Function(double) onProgress,
) async {
  final res = await client.send(http.Request('GET', Uri.parse(url)));
  if (res.statusCode != 200) throw HttpException('${res.statusCode} from $url');
  final total = res.contentLength ?? expected;
  var received = 0;
  final sink = dest.openWrite();
  try {
    await for (final chunk in res.stream) {
      sink.add(chunk);
      received += chunk.length;
      if (total > 0) onProgress((received / total).clamp(0, 1).toDouble());
    }
    await sink.flush();
    await sink.close();
  } catch (e) {
    await sink.close().catchError((_) {});
    rethrow;
  }
}

/// Streams every file of [zip] into [target]. The archive is decoded from an
/// [InputFileStream], so a 1.3GB artifact never lands in memory at once.
Future<void> extractZipToDirectory(File zip, Directory target) async {
  final root = target.absolute.path;
  final input = InputFileStream(zip.path);
  try {
    final archive = ZipDecoder().decodeStream(input);
    for (final entry in archive) {
      if (!entry.isFile) continue;
      final out = File('$root${Platform.pathSeparator}${entry.name}');
      final path = out.absolute.path;
      if (path != root && !path.startsWith('$root${Platform.pathSeparator}')) {
        throw FormatException('zip entry escapes target: ${entry.name}');
      }
      await out.parent.create(recursive: true);
      final sink = OutputFileStream(out.path);
      try {
        entry.write(sink);
        await sink.close();
      } catch (e) {
        await sink.close().catchError((_) {});
        rethrow;
      }
    }
  } finally {
    input.closeSync();
  }
}

/// Removes the selected model from whichever engine owns it.
Future<void> deleteLocalLlmModel(String id) async {
  final m = localLlmModel(id);
  if (m == null) return;
  if (m.engine == LocalLlmEngine.edgeLlama) {
    await ensureEdgeLlmInitialized();
    if (await FlutterEdgeAi.isModelInstalled(m.slug)) {
      await FlutterEdgeAi.uninstallModel(m.slug);
    }
    final sources = await _readEdgeSources();
    if (sources.remove(m.id) != null) {
      final f = await _edgeSourceMemo();
      await f.writeAsString(jsonEncode(sources), flush: true);
    }
    return;
  }
  final dir = await cactusModelDir(m.slug);
  if (await dir.exists()) await dir.delete(recursive: true);
}

/// The 0.6B GGUF the old llama_cpp_dart surface downloaded is dead weight
/// (~378MB). Deleting it is safe: no code reads that path any more.
Future<void> purgeLegacyLocalLlmModel() async {
  try {
    final support = await getApplicationSupportDirectory();
    final legacy = File('${support.path}/models/llm/qwen3-0.6b-q4_k_m.gguf');
    if (await legacy.exists()) await legacy.delete();
  } catch (_) {
    // Best effort: an unreadable legacy path must not fail the cards page.
  }
}
```

- [ ] **Step 3: 静态分析**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat analyze lib/local_backend/local_llm_models.dart
```

Expected: `No issues found!`。

---

## Task 4: 两个 backend

**Files:**
- Create: `app/lib/local_backend/local_llm_backends.dart`

- [ ] **Step 1: 写文件**

```dart
/// The two inference runtimes behind the `local-llm` card.
library;

import 'package:cactus/models/types.dart';
import 'package:cactus/src/services/context.dart';
import 'package:flutter_backend/embedded.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart';

import 'local_llm_models.dart';

/// One loaded engine. Stateless per call: each `complete`/`stream` builds a
/// fresh chat/session on top of the cached model handle.
abstract class LocalLlmBackend {
  Future<LlmReply> complete(List<Map<String, String>> messages, {double? temperature});
  Stream<String> stream(List<Map<String, String>> messages, {double? temperature});
  Future<void> dispose();
}

LocalLlmBackend createLocalLlmBackend(
  LocalLlmModel model, {
  int contextSize = 2048,
  int maxTokens = 768,
}) =>
    switch (model.engine) {
      LocalLlmEngine.edgeLlama =>
        EdgeLlmBackend(model, contextSize: contextSize, maxTokens: maxTokens),
      LocalLlmEngine.cactus =>
        CactusLlmBackend(model, contextSize: contextSize, maxTokens: maxTokens),
    };

const _notDownloaded =
    'on-device llm model not downloaded (请在供应商卡片里下载本地 LLM 模型)';

/// Edge AI (`flutter_edge_ai` + `flutter_edge_ai_llama`), GGUF on llama.cpp.
class EdgeLlmBackend implements LocalLlmBackend {
  EdgeLlmBackend(this.model, {this.contextSize = 2048, this.maxTokens = 768});

  final LocalLlmModel model;
  final int contextSize;
  final int maxTokens;

  InferenceModel? _loaded;

  Future<InferenceModel> _ensureModel() async {
    final existing = _loaded;
    if (existing != null) return existing;
    await ensureEdgeLlmInitialized();
    if (!await FlutterEdgeAi.isModelInstalled(model.slug)) {
      throw LlmException(_notDownloaded);
    }
    await _activate();
    final loaded = await FlutterEdgeAi.getActiveModel(maxTokens: contextSize);
    _loaded = loaded;
    return loaded;
  }

  /// `install()` is idempotent when the source matches: it activates an
  /// already-installed file without downloading. The recorded source is used
  /// so a mirror fallback at download time does not turn switching into a
  /// re-download.
  Future<void> _activate() async {
    final wanted = model.slug.split('.').first;
    if (FlutterEdgeAi.activeModelSpec?.name == wanted) return;
    final url = await edgeLlmSource(model);
    await FlutterEdgeAi.installModel(
      modelType: ModelType.qwen35,
      fileType: ModelFileType.gguf,
    )
        .fromNetwork(url, filename: model.slug, expectedSize: model.sizeBytes)
        .install();
  }

  ({String? system, List<Message> turns}) _prepare(List<Map<String, String>> messages) {
    final systems = <String>[];
    final turns = <Message>[];
    for (final m in messages) {
      final role = m['role'] ?? 'user';
      final content = m['content'] ?? '';
      if (role == 'system') {
        if (content.isNotEmpty) systems.add(content);
      } else {
        turns.add(Message.text(text: content, isUser: role != 'assistant'));
      }
    }
    return (system: systems.isEmpty ? null : systems.join('\n\n'), turns: turns);
  }

  Future<InferenceChat> _openChat(
    List<Map<String, String>> messages,
    double? temperature,
  ) async {
    final loaded = await _ensureModel();
    final prepared = _prepare(messages);
    final chat = await loaded.openChat(
      temperature: temperature ?? 0.7,
      maxOutputTokens: maxTokens,
      enableThinking: false,
      systemInstruction: prepared.system,
    );
    for (final turn in prepared.turns) {
      await chat.addQuery(turn);
    }
    return chat;
  }

  @override
  Future<LlmReply> complete(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async {
    try {
      final chat = await _openChat(messages, temperature);
      try {
        final response = await chat.generateChatResponse();
        final text = response is TextResponse ? response.token : '';
        return LlmReply(content: text, model: model.id);
      } finally {
        await chat.close();
      }
    } on LlmException {
      rethrow;
    } catch (e) {
      throw LlmException('on-device llm: $e');
    }
  }

  @override
  Stream<String> stream(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async* {
    InferenceChat? chat;
    try {
      chat = await _openChat(messages, temperature);
      await for (final event in chat.generateChatResponseAsync()) {
        if (event is TextResponse && event.token.isNotEmpty) yield event.token;
      }
    } on LlmException {
      rethrow;
    } catch (e) {
      throw LlmException('on-device llm: $e');
    } finally {
      await chat?.close();
    }
  }

  @override
  Future<void> dispose() async {
    final loaded = _loaded;
    _loaded = null;
    if (loaded != null) {
      try {
        await loaded.close();
      } catch (_) {
        // The native side may already be gone; dropping the reference is fine.
      }
    }
  }
}

/// Cactus int4 weights. Only `CactusContext` (FFI + isolate) is used:
/// `CactusLM` fetches a quantization value from Supabase on every call and
/// initializes telemetry unconditionally, which this offline-first app cannot
/// accept. Importing the private `src/` path is the price; `cactus` is pinned.
class CactusLlmBackend implements LocalLlmBackend {
  CactusLlmBackend(this.model, {this.contextSize = 2048, this.maxTokens = 768});

  final LocalLlmModel model;
  final int contextSize;
  final int maxTokens;

  int? _handle;

  Future<int> _ensureHandle() async {
    final existing = _handle;
    if (existing != null) return existing;
    if (!await isLocalLlmModelDownloaded(model.id)) {
      throw LlmException(_notDownloaded);
    }
    final dir = await cactusModelDir(model.slug);
    final (handle, message) = await CactusContext.initContext(dir.path, contextSize);
    if (handle == null) {
      // A corrupt or half-extracted directory would fail every retry; drop it
      // so the card's download action can start clean.
      await deleteLocalLlmModel(model.id);
      throw LlmException('on-device llm init failed: $message (模型已清理,请重新下载)');
    }
    _handle = handle;
    return handle;
  }

  List<ChatMessage> _messages(List<Map<String, String>> messages) => [
        for (final m in messages)
          ChatMessage(
            content: m['content'] ?? '',
            role: switch (m['role']) {
              'assistant' => 'assistant',
              'system' => 'system',
              _ => 'user',
            },
          ),
      ];

  CactusCompletionParams _params(double? temperature) => CactusCompletionParams(
        model: model.slug,
        temperature: temperature,
        maxTokens: maxTokens,
      );

  @override
  Future<LlmReply> complete(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async {
    try {
      final handle = await _ensureHandle();
      final result = await CactusContext.completion(
        handle,
        _messages(messages),
        _params(temperature),
        4,
      );
      if (!result.success) throw LlmException('on-device llm: ${result.response}');
      return LlmReply(content: result.response, model: model.id);
    } on LlmException {
      rethrow;
    } catch (e) {
      throw LlmException('on-device llm: $e');
    }
  }

  @override
  Stream<String> stream(
    List<Map<String, String>> messages, {
    double? temperature,
  }) async* {
    try {
      final handle = await _ensureHandle();
      yield* CactusContext.completionStream(
        handle,
        _messages(messages),
        _params(temperature),
        4,
      ).stream;
    } on LlmException {
      rethrow;
    } catch (e) {
      throw LlmException('on-device llm: $e');
    }
  }

  @override
  Future<void> dispose() async {
    final handle = _handle;
    _handle = null;
    if (handle != null) CactusContext.freeContext(handle);
  }
}
```

- [ ] **Step 2: analyze**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat analyze lib/local_backend/local_llm_backends.dart
```

Expected: `No issues found!`。若 `cactus/src/services/context.dart` 的 `implementation_imports` lint 报警,在 import 上方加:

```dart
// ignore: implementation_imports
```

- [ ] **Step 3: 提交**

```powershell
git add app/lib/local_backend/local_llm_models.dart app/lib/local_backend/local_llm_backends.dart app/test/unit/local_backend/local_llm_models_test.dart
git commit -m "feat(app): add cactus and edge-ai model registry and backends"
```

---

## Task 5: `OnDeviceLlmSurface` 路由化

**Files:**
- Modify: `app/lib/local_backend/local_llm_surface.dart`
- Create: `app/test/unit/local_backend/local_llm_surface_test.dart`

- [ ] **Step 1: 先写失败的测试**

`app/test/unit/local_backend/local_llm_surface_test.dart`:

```dart
import 'package:flutter_backend/embedded.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:omi/local_backend/local_llm_backends.dart';
import 'package:omi/local_backend/local_llm_models.dart';
import 'package:omi/local_backend/local_llm_surface.dart';

class _FakeBackend implements LocalLlmBackend {
  _FakeBackend(this.model, this.tokens);
  final LocalLlmModel model;
  final List<String> tokens;
  double? lastTemperature;
  int disposed = 0;

  @override
  Future<LlmReply> complete(List<Map<String, String>> messages, {double? temperature}) async {
    lastTemperature = temperature;
    return LlmReply(content: tokens.join(), model: model.id);
  }

  @override
  Stream<String> stream(List<Map<String, String>> messages, {double? temperature}) async* {
    lastTemperature = temperature;
    for (final t in tokens) {
      yield t;
    }
  }

  @override
  Future<void> dispose() async {
    disposed++;
  }
}

void main() {
  test('dispatches by model prefix and reports the actual model', () async {
    final made = <_FakeBackend>[];
    final surface = OnDeviceLlmSurface(backendFactory: (m) {
      final b = _FakeBackend(m, ['好']);
      made.add(b);
      return b;
    });

    final cactus = await surface.complete([
      {'role': 'user', 'content': 'hi'}
    ], model: 'cactus-qwen3.5-2b-int4');
    expect(cactus.content, '好');
    expect(cactus.model, 'cactus-qwen3.5-2b-int4');
    expect(made.single.model.id, 'cactus-qwen3.5-2b-int4');

    final edge = await surface.complete([
      {'role': 'user', 'content': 'hi'}
    ], model: 'edge-llama-qwen3.5-2b-q4_k_m');
    expect(edge.model, 'edge-llama-qwen3.5-2b-q4_k_m');
    expect(made, hasLength(2));
    expect(made.first.disposed, 1, reason: 'switching model disposes the old backend');
  });

  test('unknown or missing model falls back to the registry default', () async {
    final made = <_FakeBackend>[];
    final surface = OnDeviceLlmSurface(backendFactory: (m) {
      final b = _FakeBackend(m, ['ok']);
      made.add(b);
      return b;
    });

    final reply = await surface.complete([
      {'role': 'user', 'content': 'hi'}
    ], model: 'qwen3-0.6b-q4_k_m');
    expect(reply.model, kLocalLlmModels.first.id);
    expect(made.single.model.id, kLocalLlmModels.first.id);
  });

  test('complete and stream both strip a think block', () async {
    final surface = OnDeviceLlmSurface(
      backendFactory: (m) => _FakeBackend(m, ['<thi', 'nk>秘密</thi', 'nk>答案']),
    );
    final reply = await surface.complete([
      {'role': 'user', 'content': 'hi'}
    ]);
    expect(reply.content, '答案');
    final deltas = await surface.stream([
      {'role': 'user', 'content': 'hi'}
    ]).toList();
    expect(deltas.join(), '答案');
  });

  test('passes temperature through', () async {
    _FakeBackend? made;
    final surface = OnDeviceLlmSurface(backendFactory: (m) => made = _FakeBackend(m, ['x']));
    await surface.complete([
      {'role': 'user', 'content': 'hi'}
    ], temperature: 0.2);
    expect(made!.lastTemperature, 0.2);
  });
}
```

- [ ] **Step 2: 跑测试确认失败**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat test test/unit/local_backend/local_llm_surface_test.dart
```

Expected: 编译失败(`backendFactory` 不存在)。

- [ ] **Step 3: 重写 surface**

`app/lib/local_backend/local_llm_surface.dart` 只保留 `OnDeviceLlmSurface`,以及原样保留的 `stripThink` / `stripThinkStream`。文件头部:

```dart
/// `local-llm` card. Routes each request to the engine encoded in the model
/// id prefix, then to that engine's backend. The card exposes four entries:
///
/// - `edge-llama-*`  -> flutter_edge_ai + flutter_edge_ai_llama (GGUF)
/// - `cactus-*`      -> Cactus `CactusContext` FFI (int4 weights)
///
/// Qwen3.5 is a hybrid thinking model: replies may open with a ` thinking…`
/// block. Both entry points strip it — the pipeline's strict-JSON prompts
/// must never see reasoning preambles.
library;

import 'package:flutter_backend/embedded.dart';

import 'local_llm_backends.dart';
import 'local_llm_models.dart';

class OnDeviceLlmSurface implements LlmSurface {
  OnDeviceLlmSurface({
    LocalLlmBackend Function(LocalLlmModel model)? backendFactory,
    this.contextSize = 2048,
    this.maxTokens = 768,
  }) : _backendFactory = backendFactory;

  /// Test seam. Null builds the real backend for the selected engine.
  final LocalLlmBackend Function(LocalLlmModel model)? _backendFactory;
  final int contextSize;
  final int maxTokens;

  LocalLlmBackend? _backend;
  String? _backendId;

  Future<LocalLlmBackend> _resolve(String? model) async {
    final selected = localLlmModelOrFallback(model);
    final existing = _backend;
    if (existing != null && _backendId == selected.id) return existing;
    await existing?.dispose();
    _backend = null;
    _backendId = null;
    final backend = _backendFactory?.call(selected) ??
        createLocalLlmBackend(selected, contextSize: contextSize, maxTokens: maxTokens);
    _backend = backend;
    _backendId = selected.id;
    return backend;
  }

  @override
  Future<LlmReply> complete(
    List<Map<String, String>> messages, {
    String? model,
    double? temperature,
  }) async {
    final backend = await _resolve(model);
    final reply = await backend.complete(messages, temperature: temperature);
    return LlmReply(content: stripThink(reply.content), model: _backendId);
  }

  @override
  Stream<String> stream(
    List<Map<String, String>> messages, {
    String? model,
    double? temperature,
  }) async* {
    final backend = await _resolve(model);
    yield* stripThinkStream(backend.stream(messages, temperature: temperature));
  }

  Future<void> dispose() async {
    await _backend?.dispose();
    _backend = null;
    _backendId = null;
  }
}
```

把原文件第 150-205 行的 `stripThink` / `stripThinkStream` 原样粘回文件末尾,**不要改行为**。

- [ ] **Step 4: 跑测试**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat test test/unit/local_backend/local_llm_surface_test.dart
```

Expected: `All tests passed!`(4 个测试)。

- [ ] **Step 5: 提交**

```powershell
git add app/lib/local_backend/local_llm_surface.dart app/test/unit/local_backend/local_llm_surface_test.dart
git commit -m "feat(app): route local-llm surface by engine prefix"
```

---

## Task 6: 下载队列按模型分派

**Files:**
- Modify: `app/lib/local_backend/model_bootstrap.dart`
- Modify: `app/test/unit/local_backend/model_bootstrap_test.dart`

- [ ] **Step 1: 加失败的测试**

在 `model_bootstrap_test.dart` 的 `main()` 末尾追加:

```dart
  test('local-llm bootstrap uses the card model and falls back to the default', () {
    expect(
      localLlmModelForBootstrap({'local-llm': 'cactus-qwen3.5-2b-int4'}),
      'cactus-qwen3.5-2b-int4',
    );
    expect(localLlmModelForBootstrap({'other': 'x'}), kLocalLlmModels.first.id);
    expect(localLlmModelForBootstrap(const {}), kLocalLlmModels.first.id);
  });
```

并在文件顶部补 import:

```dart
import 'package:omi/local_backend/local_llm_models.dart';
```

- [ ] **Step 2: 跑测试确认失败**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat test test/unit/local_backend/model_bootstrap_test.dart
```

Expected: 编译失败(`localLlmModelForBootstrap` 未定义)。

- [ ] **Step 3: 改 `model_bootstrap.dart`**

顶部 import 增加:

```dart
import 'package:omi/local_backend/local_llm_models.dart' as llm;
```

在 `requiredModelChannels` 之后加纯函数:

```dart
/// The `local-llm` card's selected model, or the registry default when the
/// draft has no explicit selection. Matches the card dropdown's "Default =
/// first item" rule, so the queue never downloads a model the user did not
/// pick.
String localLlmModelForBootstrap(Map<String, String> modelByChannel) =>
    modelByChannel['local-llm'] ?? llm.kLocalLlmModels.first.id;
```

把 `ensure` / `_run` 改成:

```dart
  Future<void> ensure(
    Iterable<String> channelIds, {
    Map<String, String> modelByChannel = const {},
  }) {
    final running = _running;
    if (running != null) return running;
    final ids = channelIds.where((id) => id.isNotEmpty).toSet();
    if (ids.isEmpty) return Future.value();
    _running = _run(ids, modelByChannel).whenComplete(() {
      _running = null;
      current.value = null;
      fraction.value = 0;
    });
    return _running!;
  }

  Future<void> _run(Set<String> ids, Map<String, String> modelByChannel) async {
    const api = ProviderApi();
    for (final id in ids) {
      if (id == 'local-llm') {
        final model = localLlmModelForBootstrap(modelByChannel);
        if (await llm.isLocalLlmModelDownloaded(model)) continue;
        current.value = id;
        fraction.value = 0;
        final bytes = await llm.downloadLocalLlmModel(
          model,
          onProgress: (p) => fraction.value = p,
        );
        await api.reportModelDownloaded(id, bytes);
        continue;
      }
      if (await models.isOnDeviceModelDownloaded(id)) continue;
      current.value = id;
      fraction.value = 0;
      final bytes = await models.downloadOnDeviceModel(
        id,
        onProgress: (p) => fraction.value = p.fraction,
      );
      await api.reportModelDownloaded(id, bytes);
    }
    await WakeWordListener.instance.refresh();
  }
```

`reportModelDownloaded` 的卡片 id 仍是 `local-llm`(后端行按卡记账),只有下载的 model 变了。

- [ ] **Step 4: 跑测试**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat test test/unit/local_backend/model_bootstrap_test.dart
```

Expected: `All tests passed!`。

- [ ] **Step 5: 提交**

```powershell
git add app/lib/local_backend/model_bootstrap.dart app/test/unit/local_backend/model_bootstrap_test.dart
git commit -m "feat(app): download the selected local-llm model"
```

---

## Task 7: 卡片页按模型判断就绪

**Files:**
- Modify: `app/lib/pages/settings/provider_cards_page.dart`
- Modify: `app/test/pages/settings/provider_cards_page_test.dart`

- [ ] **Step 1: 更新测试夹具**

`app/test/pages/settings/provider_cards_page_test.dart` 第 74-79 行改为:

```dart
              _channel('local-llm', '本地 LLM (端侧)',
                  capabilities: ['llm'],
                  staticModels: {
                    'llm': [
                      'edge-llama-qwen3.5-0.8b-q4_k_m',
                      'cactus-qwen3.5-0.8b-int4',
                      'edge-llama-qwen3.5-2b-q4_k_m',
                      'cactus-qwen3.5-2b-int4',
                    ]
                  },
                  requiresModel: true),
```

- [ ] **Step 2: 改 `_load` 的就绪与上报**

`app/lib/pages/settings/provider_cards_page.dart` 顶部 import 增加:

```dart
import 'package:omi/local_backend/local_llm_models.dart';
```

`_load()` 开头(`setState` 之前)加:

```dart
    // 378MB orphan from the llama_cpp_dart era; best effort.
    await purgeLegacyLocalLlmModel();
```

把 ready 计算改成:

```dart
      final ready = <String>{};
      for (final c in catalog.where((c) => c.requiresModel)) {
        if (c.id == 'local-llm') {
          final selected = settings.account(c.id)?.selectedModels['llm'] ?? '';
          if (await isLocalLlmModelDownloaded(selected)) ready.add(c.id);
        } else if (await models.isOnDeviceModelDownloaded(c.id)) {
          ready.add(c.id);
        }
      }
```

把上报循环里的 size 改成:

```dart
      for (final id in ready) {
        if (!active.values.any((ids) => ids.contains(id))) {
          final size = id == 'local-llm'
              ? (localLlmModel(settings.account(id)?.selectedModels['llm']) ?? kLocalLlmModels.first)
                  .sizeBytes
              : models.kOnDeviceModelSizeBytes[id] ?? 0;
          unawaited(
            _api
                .reportModelDownloaded(id, size)
                .then((_) => _refreshActive())
                .catchError((_) {}),
          );
        }
      }
```

- [ ] **Step 3: 选模型时清掉就绪态**

`_setModel` 的 `setState` 改为:

```dart
    setState(() {
      _draft = _withAccount(draft, next);
      // A different local-llm model is a different artifact; the old model's
      // readiness must not unlock the new one.
      if (channelId == 'local-llm') _modelReady.remove(channelId);
    });
```

- [ ] **Step 4: 下载队列带上选中模型**

`_bootstrapModels` 改为:

```dart
  Future<void> _bootstrapModels({required bool includeVoiceWake}) async {
    final pending = _pendingModels(includeVoiceWake: includeVoiceWake);
    if (pending.isEmpty) return;
    try {
      await ModelBootstrap.instance.ensure(
        pending,
        modelByChannel: {'local-llm': _selectedLocalLlmModel().id},
      );
      if (!mounted) return;
      await _load();
      if (mounted) OmiFeedback.confirm(context, context.l10n.providerModelDownloaded);
    } catch (_) {
      if (mounted) OmiFeedback.error(context, context.l10n.providerModelDownloadFailed);
    }
  }

  LocalLlmModel _selectedLocalLlmModel() =>
      localLlmModel(_draft?.account('local-llm')?.selectedModels['llm']) ?? kLocalLlmModels.first;
```

- [ ] **Step 5: 跑卡片页测试**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat test test/pages/settings/provider_cards_page_test.dart
```

Expected: `All tests passed!`。若报 `MissingPluginException`,说明 `isLocalLlmModelDownloaded` 内部已吞掉(它 catch 所有异常);确认没有在页面里直接调用 `FlutterEdgeAi`。

- [ ] **Step 6: 提交**

```powershell
git add app/lib/pages/settings/provider_cards_page.dart app/test/pages/settings/provider_cards_page_test.dart
git commit -m "feat(app): gate local-llm card on the selected engine model"
```

---

## Task 8: 后端路由注释与测试

**Files:**
- Modify: `tools/flutter_backend/lib/src/router.dart`
- Modify: `tools/flutter_backend/test/provider_test.dart`

- [ ] **Step 1: 改 `router.dart` 注释**

`tools/flutter_backend/lib/src/router.dart` 第 391-393 行的默认值说明改为

```dart
      // default selection (whisper 'tiny', sensevoice 'int8', llm
      // 'edge-llama-qwen3.5-0.8b-q4_k_m'). Every requiresModel card has exactly
      // one capability today; firstOrNull keeps that assumption local.
```

- [ ] **Step 2: 改 provider 测试的模型 id**

`tools/flutter_backend/test/provider_test.dart` 4 处:

```
qwen3-0.6b-q4_k_m
```

全部替换为:

```
edge-llama-qwen3.5-0.8b-q4_k_m
```

同时把第 380 行的 `sizeBytes: 435159680` 改成 `532517120`(一致性,不是断言必需)。

- [ ] **Step 3: 跑后端测试**

```powershell
cd tools/flutter_backend
& D:\tools\flutter\bin\dart.exe test test/provider_test.dart
```

Expected: `All tests passed!`

- [ ] **Step 4: 提交**

```powershell
git add tools/flutter_backend/lib/src/router.dart tools/flutter_backend/test/provider_test.dart
git commit -m "test(backend): use the new local-llm model ids"
```

---

## Task 9: 清理旧下载器与文档

**Files:**
- Modify: `app/lib/local_backend/on_device_models.dart`
- Modify: `app/lib/local_backend/on_device_surfaces.dart`
- Modify: `app/lib/local_backend/embedded_backend.dart`
- Modify: `.trae/documents/on-device-third-party-adoption.md`
- Modify: `docs/test-plans/2026-12-01-on-device-real-device.md`

- [ ] **Step 1: 删掉 `on_device_models.dart` 的 local-llm**

删除 `kOnDeviceModels` 里的整段(以文件当前内容为准,当前是):

```dart
  // On-device LLM: Qwen3 0.6B Q4_K_M GGUF (llama.cpp via llama_cpp_dart).
  'local-llm': [
    OnDeviceModelFile('llm/qwen3-0.6b-q4_k_m.gguf', [
      '${_hf}unsloth/Qwen3-0.6B-GGUF/resolve/main/Qwen3-0.6B-Q4_K_M.gguf',
      '${_hfBackup}unsloth/Qwen3-0.6B-GGUF/resolve/main/Qwen3-0.6B-Q4_K_M.gguf',
    ]),
  ],
```

同时删除 `kOnDeviceModelSizeBytes` 里的:

```dart
  'local-llm': 396705472, // Qwen3-0.6B Q4_K_M gguf
```

- [ ] **Step 2: 更新注释**

`app/lib/local_backend/on_device_surfaces.dart` 顶部注释第 21 行:

```dart
/// is routed to `OnDeviceLlmSurface` (Cactus int4 or Edge AI GGUF, chosen by
/// the card's model id; loads lazily after the user downloads the model);
```

`app/lib/local_backend/embedded_backend.dart` 第 60 行注释:

```dart
    // TTS, bge embeddings, on-device LLM (cactus / edge AI), sherpa
    // diarization and denoise).
```

- [ ] **Step 3: 同步选型文档**

`.trae/documents/on-device-third-party-adoption.md` 的 `### 任务 1 local-llm 卡片(llama_cpp_dart)` 一节,标题与正文改为:

```md
### 任务 1 local-llm 卡片(Cactus + flutter_edge_ai)

- app 加 `cactus: 1.3.0`、`flutter_edge_ai: ^2.8.0`、`flutter_edge_ai_llama: ^0.2.0`;删除 `llama_cpp_dart`。
- 单卡 + 模型选择:四个条目(0.8B/2B × Cactus/Edge AI),默认 `edge-llama-qwen3.5-0.8b-q4_k_m`。
- `app/lib/local_backend/local_llm_models.dart`:注册表 + 下载/就绪/删除;Cactus 用 `CactusContext` FFI + `archive` 流式解压,Edge 用 `install()`。
- `app/lib/local_backend/local_llm_backends.dart`:两个 backend,`OnDeviceLlmSurface` 按 id 前缀路由。
- 详见 `docs/superpowers/specs/2026-12-02-on-device-llm-engine-replacement-design.md`。
```

- [ ] **Step 4: 记录真机测试项**

`docs/test-plans/2026-12-01-on-device-real-device.md` 末尾追加:

```md
## 端侧 LLM 引擎替换(2026-12-02)

- 四个模型各下载一次、各生成一次;飞行模式下 0.8B 与 2B 均可用。
- 在 Edge 两个模型间来回切换:不重新下载,只激活。
- 4GB 与 8GB 机型各跑一次 2B:失败是 `LlmException`,不是进程被杀。
- 旧 `qwen3-0.6b-q4_k_m.gguf` 在首次进入供应商卡片页后被删除。
```

- [ ] **Step 5: 提交**

```powershell
git add app/lib/local_backend/on_device_models.dart app/lib/local_backend/on_device_surfaces.dart app/lib/local_backend/embedded_backend.dart .trae/documents/on-device-third-party-adoption.md docs/test-plans/2026-12-01-on-device-real-device.md
git commit -m "docs: record the on-device llm engine replacement"
```

---

## Task 10: 全量验证

- [ ] **Step 1: 无残留引用**

```powershell
Select-String -Path (Get-ChildItem -Recurse -Include *.dart,*.yaml,*.gradle | Select-Object -ExpandProperty FullName) -Pattern "llama_cpp_dart|qwen3-0.6b-q4_k_m|llama-cpp-dart" |
  Select-Object Path, LineNumber, Line
```

Expected: 只剩历史文档/本计划/spec 命中;代码与 pubspec 无命中。

- [ ] **Step 2: App 单测**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat test test/unit/local_backend/ test/pages/settings/provider_cards_page_test.dart
```

Expected: `All tests passed!`

- [ ] **Step 3: 后端测试**

```powershell
cd tools/flutter_backend
& D:\tools\flutter\bin\dart.exe test
```

Expected: `All tests passed!`

- [ ] **Step 4: 全量 hermetic 套件**

```powershell
cd app
& "C:\Program Files\Git\bin\bash.exe" test.sh
```

Expected: 退出码 0。没有 Git Bash 时用 `wsl bash test.sh`。

- [ ] **Step 5: preflight**

```powershell
python .github\scripts\pr_preflight.py --lane local --base origin/main
```

Expected: 通过(或只缺 PR body 相关项)。

- [ ] **Step 6: Android 构建(门 6/7 复核)**

```powershell
cd app
& D:\tools\flutter\bin\flutter.bat build apk --debug --flavor dev --target-platform android-arm64
```

Expected: `Built app\build\app\outputs\flutter-apk\app-dev-debug.apk`。

- [ ] **Step 7: 最终提交**

```powershell
git status --short
git add <本计划新建/修改且尚未提交的文件>
git commit -m "test: verify on-device llm engines"
```

---

## 自审清单

- Spec 覆盖:卡片定义(§4.1)、surface 分派(§4.2)、注册表(§4.3)、两个 backend(§4.4)、下载队列(§4.5)、依赖删除(§4.6)、初始化时机(§4.7)、失败与回退(§5)、测试(§6)、验证门(§7)、迁移与回滚(§8)、风险(§9)、验收(§10)均有对应 Task。
- 占位符:无 TODO/TBD;每个测试与实现步骤都有可执行代码。
- 类型一致性:`LocalLlmEngine` / `LocalLlmModel` / `LocalLlmBackend` / `localLlmModelOrFallback` 在计划内名称一致。
- 已知取舍:
  - 2B 不做机型过滤,低内存靠 `initContext` 失败路径。
  - Edge 激活复用下载来源 URL(记录在 `<documents>/models/edge-sources.json`),避免切换模型重下。
  - 卡片页用 `isLocalLlmModelDownloaded` 的空选择返回 `false`,不触发 Edge 初始化。

---

## 附录:注册表文件全文

Task 2 的 `app/lib/local_backend/local_llm_models.dart` 初始内容(之后由 Task 3 追加存储函数):

```dart
/// On-demand models for the `local-llm` card: two engines (Cactus int4,
/// Edge AI GGUF) times two sizes (0.8B, 2B). Each engine owns its storage:
/// Cactus unpacks a zip under `<documents>/models/<slug>/`, Edge AI installs
/// the GGUF into its own directory. Nothing lands in
/// `<app support>/models/` any more.
library;

/// Which runtime loads a [LocalLlmModel].
enum LocalLlmEngine { cactus, edgeLlama }

/// One selectable entry of the `local-llm` card.
class LocalLlmModel {
  const LocalLlmModel({
    required this.id,
    required this.engine,
    required this.sizeBytes,
    required this.slug,
    required this.mirrorUrls,
  });

  /// Provider-card model id; the `edge-llama-` / `cactus-` prefix is the only
  /// dispatch signal.
  final String id;
  final LocalLlmEngine engine;

  /// Published artifact size, used for progress and the install expectation.
  final int sizeBytes;

  /// Cactus: model directory name under `<documents>/models/`.
  /// Edge AI: installed file name, extension included.
  final String slug;

  /// Tried in order: hf-mirror.com first, huggingface.co second.
  final List<String> mirrorUrls;
}

const _hfMirror = 'https://hf-mirror.com/';
const _hf = 'https://huggingface.co/';

const List<LocalLlmModel> kLocalLlmModels = [
  LocalLlmModel(
    id: 'edge-llama-qwen3.5-0.8b-q4_k_m',
    engine: LocalLlmEngine.edgeLlama,
    sizeBytes: 532517120,
    slug: 'qwen3.5-0.8b-q4_k_m.gguf',
    mirrorUrls: [
      '${_hfMirror}unsloth/Qwen3.5-0.8B-GGUF/resolve/main/Qwen3.5-0.8B-Q4_K_M.gguf',
      '${_hf}unsloth/Qwen3.5-0.8B-GGUF/resolve/main/Qwen3.5-0.8B-Q4_K_M.gguf',
    ],
  ),
  LocalLlmModel(
    id: 'cactus-qwen3.5-0.8b-int4',
    engine: LocalLlmEngine.cactus,
    sizeBytes: 572752875,
    slug: 'qwen3.5-0.8b',
    mirrorUrls: [
      '${_hfMirror}Cactus-Compute/Qwen3.5-0.8B/resolve/main/weights/qwen3.5-0.8b-int4.zip',
      '${_hf}Cactus-Compute/Qwen3.5-0.8B/resolve/main/weights/qwen3.5-0.8b-int4.zip',
    ],
  ),
  LocalLlmModel(
    id: 'edge-llama-qwen3.5-2b-q4_k_m',
    engine: LocalLlmEngine.edgeLlama,
    sizeBytes: 1280835840,
    slug: 'qwen3.5-2b-q4_k_m.gguf',
    mirrorUrls: [
      '${_hfMirror}unsloth/Qwen3.5-2B-GGUF/resolve/main/Qwen3.5-2B-Q4_K_M.gguf',
      '${_hf}unsloth/Qwen3.5-2B-GGUF/resolve/main/Qwen3.5-2B-Q4_K_M.gguf',
    ],
  ),
  LocalLlmModel(
    id: 'cactus-qwen3.5-2b-int4',
    engine: LocalLlmEngine.cactus,
    sizeBytes: 1327893436,
    slug: 'qwen3.5-2b',
    mirrorUrls: [
      '${_hfMirror}Cactus-Compute/Qwen3.5-2B/resolve/main/weights/qwen3.5-2b-int4.zip',
      '${_hf}Cactus-Compute/Qwen3.5-2B/resolve/main/weights/qwen3.5-2b-int4.zip',
    ],
  ),
];

/// Exact id match only; a retired id (`qwen3-0.6b-q4_k_m`) returns null so the
/// caller can fall back to the default.
LocalLlmModel? localLlmModel(String? id) {
  if (id == null || id.isEmpty) return null;
  for (final m in kLocalLlmModels) {
    if (m.id == id) return m;
  }
  return null;
}

/// The card's "no selection" default, also the route's fallback.
LocalLlmModel localLlmModelOrFallback(String? id) => localLlmModel(id) ?? kLocalLlmModels.first;
```