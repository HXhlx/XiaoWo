# 端侧 LLM 适配层替换:llama_cpp_dart → Cactus + flutter_edge_ai

日期:2026-12-02
状态:已批准

> **后续更新（M21）：** 本文是 2026-12-02 的历史设计记录，其中的 `2048` 上下文取值已被 `feat/m21-llm-context-budget` 取代。当前实现按模型档位分档：0.8B → `4096`、2B → `8192`，见 `app/lib/local_backend/local_llm_models.dart` 的 `kLocalLlmContextSmall` / `kLocalLlmContextLarge`，以及 `local_llm_backends.dart` / `local_llm_surface.dart`。此处的历史结论不作改写。

## 1. 背景与目标

`local-llm` 卡当前由 `llama_cpp_dart 0.9.0-dev.12` 提供,原生侧由该包的
native-assets build hook 打进 APK(包内 16 KB 对齐的 AAR,含
`libllama.so` / `libggml*.so`;仓库里没有副本),模型是 Qwen3-0.6B
Q4_K_M GGUF(2025-04)。

当前方案有三个问题:

1. 依赖是 dev 预发布版,原生层随包升级,仓库无法单独核对。
2. `libllama.so` / `libggml*.so` 的 16 KB 页对齐由上游包决定,已在
   `docs/test-plans/2026-12-01-on-device-real-device.md` 记为风险。
3. 只有一条推理后端,没有第二实现可比对。

目标:用 **Cactus** 和 **flutter_edge_ai**(GGUF 引擎)接管适配层,
删除 `llama_cpp_dart` 依赖,`LlmSurface` 契约与卡片语义不变。

模型同时换代到 **Qwen3.5**(2026-02,Apache 2.0),两个档位:
**0.8B**(约 530MB)与 **2B**(约 1.28GB)。Qwen3-0.6B 已落后约 20 个月;
Qwen4 目前只有闭源 API `Qwen4-Max`,Hugging Face 上没有任何开放权重,
所以 Qwen3.5 是当前可下载的最新开放档。0.8B 是默认,2B 供 6GB+ 机型自选。

`flutter_gemma` 已停更并改名为 `flutter_edge_ai`,不单独引入。

## 2. 范围

### 在范围内

- `local-llm` 卡改为「单卡 + 卡内引擎/模型选择」,四个可选条目(两个引擎 × 两个档位):
  - `edge-llama-qwen3.5-0.8b-q4_k_m` — 默认,GGUF,llamadart 加载
  - `cactus-qwen3.5-0.8b-int4` — Cactus 自带 int4 权重
  - `edge-llama-qwen3.5-2b-q4_k_m` — GGUF,2B
  - `cactus-qwen3.5-2b-int4` — Cactus int4,2B
- 新增 `app/lib/local_backend/local_llm_models.dart`:四个模型的下载 / 就绪 / 删除。
- `OnDeviceLlmSurface` 改为按模型 id 前缀分派到两个 backend。
- `stripThink` / `stripThinkStream` 行为保留,三条路径共用。
- 删除 `llama_cpp_dart` 依赖与 `build.gradle` 中关于旧 AAR 的注释。
- 同步卡片标签、文档、测试。

### 不在范围内(非目标)

- `flutter_edge_ai_litertlm`(LiteRT-LM)。它要求 `minSdk 30`,当前 29;
  已决定不为它抬升 minSdk。
- iOS / macOS / Windows / Linux 的本地 LLM。当前 `local-llm` 实际只在 Android
  可用(依赖的 native-assets 仅 Android),本次维持「仅 Android」。
- Cactus 的 STT / RAG / 工具调用能力。本次只取 Cactus 的文本补全 FFI。
- 新增引擎级持久化字段。引擎选择即模型选择。
- 改动 `ProviderRouter`、`LlmSurface`、`ProviderSettings` 契约。

## 3. 现状锚点

| 关注点 | 位置 |
|---|---|
| LLM surface | `app/lib/local_backend/local_llm_surface.dart`(`OnDeviceLlmSurface`、`stripThink`) |
| surface 注入 | `app/lib/local_backend/on_device_surfaces.dart:46` |
| 模型下载器 | `app/lib/local_backend/on_device_models.dart`(`kOnDeviceModels['local-llm']`、`isOnDeviceModelDownloaded`、`deleteOnDeviceModel`) |
| 下载队列 | `app/lib/local_backend/model_bootstrap.dart`(`requiredModelChannels`、`ModelBootstrap._run`) |
| 卡片定义 | `tools/flutter_backend/lib/src/provider_catalog.dart:176-186` |
| 路由分派 | `tools/flutter_backend/lib/src/provider_router.dart:309-360`(`_RoutingLlm`,把 `c.model` 透传给 surface) |
| 契约 | `tools/flutter_backend/lib/src/provider_surfaces.dart`(`LlmSurface` / `LlmReply` / `LlmException`) |
| 卡片页 | `app/lib/pages/settings/provider_cards_page.dart`(`_modelRow`、`_pendingModels`、`_bootstrapModels`、`_load` 的 ready 计算) |
| 依赖 | `app/pubspec.yaml:155` |
| 原生产物 | `llama_cpp_dart` 的 native-assets build hook(包内 AAR,仓库无副本)、`app/android/app/build.gradle:199` 起注释 |
| 测试 | `app/test/pages/settings/provider_cards_page_test.dart:74`、`tools/flutter_backend/test/provider_test.dart` |

关键既有事实:`ProviderRouter` 已把每张卡选中的模型 id 作为 `model:` 传给
`LlmSurface.complete/stream`(`provider_router.dart:317-318`)。所以「引擎选择」
不需要新字段,直接编码在模型 id 前缀里。

## 4. 设计

### 4.1 卡片与模型 id

`provider_catalog.dart` 的 `local-llm` 条目:

```dart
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

- 列表首项是默认值(卡片页 `_modelRow` 的空选择回落到 `staticModels` 首项)。
  首项必须是 `kLocalLlmModels` 的第一项,两处顺序由单测锁定。
- 顺序固定为 0.8B 两档在前、2B 两档在后:默认 0.8B,2B 是显式升级选择。
- 2B 条目始终列出,不做机型过滤(卡片页拿不到 `physicalRamSize`,后端
  catalog 也不该依赖设备信息)。低内存设备选 2B 时,`initContext` 返回空
  handle 走 5 节的失败路径,而不是静默降级。
- 若验证门 1 里某个引擎的 16 KB 页对齐不过,删掉该引擎的两个条目;
  剩下的引擎升为首项。
- 下拉直接显示模型 id,与现有 `qwen3-0.6b-q4_k_m` 同风格,不新增本地化标签表。
- 前缀 `edge-llama-` / `cactus-` 是唯一的分派依据。

### 4.2 surface 分派

`OnDeviceLlmSurface` 保留类名与 `LlmSurface` 实现,内部改为路由器:

```dart
abstract class LocalLlmBackend {
  Future<LlmReply> complete(List<Map<String, String>> messages, {double? temperature});
  Stream<String> stream(List<Map<String, String>> messages, {double? temperature});
  Future<void> dispose();
}
```

- `complete/stream` 先解析 `model`,取 `LocalLlmModel`(见 4.3),
  再按 `engine` 取/建对应 backend。
- 未知或缺失的 `model` 回落到 `kLocalLlmModels.first`(与现有 `_findModelFile`
  的「回落到唯一已下载」策略一致),并在 `LlmReply.model` 里回报实际使用的 id。
- `complete` 出口统一 `stripThink`, `stream` 统一 `stripThinkStream`。
- backend 懒加载并缓存;切换模型时 `dispose` 旧的。
- `dispose()` 关闭当前 backend。

`on_device_surfaces.dart:46` 不变(`{'local-llm': OnDeviceLlmSurface()}`)。

### 4.3 模型注册表

新文件 `app/lib/local_backend/local_llm_models.dart`:

```dart
enum LocalLlmEngine { cactus, edgeLlama }

class LocalLlmModel {
  const LocalLlmModel({
    required this.id,
    required this.engine,
    required this.sizeBytes,
    required this.slug,       // Cactus 的模型目录名;Edge 的安装文件名
    required this.mirrorUrls, // 国内优先
  });
  final String id;
  final LocalLlmEngine engine;
  final int sizeBytes;
  final String slug;
  final List<String> mirrorUrls;
}

const List<LocalLlmModel> kLocalLlmModels = [
  LocalLlmModel(
    id: 'edge-llama-qwen3.5-0.8b-q4_k_m',
    engine: LocalLlmEngine.edgeLlama,
    sizeBytes: 532517120,
    slug: 'qwen3.5-0.8b-q4_k_m.gguf',
    mirrorUrls: [
      'https://hf-mirror.com/unsloth/Qwen3.5-0.8B-GGUF/resolve/main/Qwen3.5-0.8B-Q4_K_M.gguf',
      'https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF/resolve/main/Qwen3.5-0.8B-Q4_K_M.gguf',
    ],
  ),
  LocalLlmModel(
    id: 'cactus-qwen3.5-0.8b-int4',
    engine: LocalLlmEngine.cactus,
    sizeBytes: 572752875,
    slug: 'qwen3.5-0.8b',
    mirrorUrls: [
      'https://hf-mirror.com/Cactus-Compute/Qwen3.5-0.8B/resolve/main/weights/qwen3.5-0.8b-int4.zip',
      'https://huggingface.co/Cactus-Compute/Qwen3.5-0.8B/resolve/main/weights/qwen3.5-0.8b-int4.zip',
    ],
  ),
  LocalLlmModel(
    id: 'edge-llama-qwen3.5-2b-q4_k_m',
    engine: LocalLlmEngine.edgeLlama,
    sizeBytes: 1280835840,
    slug: 'qwen3.5-2b-q4_k_m.gguf',
    mirrorUrls: [
      'https://hf-mirror.com/unsloth/Qwen3.5-2B-GGUF/resolve/main/Qwen3.5-2B-Q4_K_M.gguf',
      'https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/resolve/main/Qwen3.5-2B-Q4_K_M.gguf',
    ],
  ),
  LocalLlmModel(
    id: 'cactus-qwen3.5-2b-int4',
    engine: LocalLlmEngine.cactus,
    sizeBytes: 1327893436,
    slug: 'qwen3.5-2b',
    mirrorUrls: [
      'https://hf-mirror.com/Cactus-Compute/Qwen3.5-2B/resolve/main/weights/qwen3.5-2b-int4.zip',
      'https://huggingface.co/Cactus-Compute/Qwen3.5-2B/resolve/main/weights/qwen3.5-2b-int4.zip',
    ],
  ),
];

LocalLlmModel? localLlmModel(String? id);
Future<bool> isLocalLlmModelDownloaded(String? id);
Future<int> downloadLocalLlmModel(String id, {required void Function(double) onProgress});
Future<void> deleteLocalLlmModel(String id);
```

- `localLlmModel` 精确匹配 id;不中返回 `null`,由 surface 回落到
  `kLocalLlmModels.first`。不做模糊匹配。
- `downloadLocalLlmModel` 与 `deleteLocalLlmModel` 是唯一能碰引擎模型目录的
  入口;Cactus 的 `<documents>/models/<slug>/` 与 Edge 的安装目录都只从这里进。
- `on_device_models.dart` 删除 `'local-llm'` 条目与 `kOnDeviceModelSizeBytes['local-llm']`,
  其余卡片不变。`isOnDeviceModelDownloaded('local-llm')` 因此返回 `false`,
  调用点改为 `isLocalLlmModelDownloaded`。

### 4.4 两个 backend 的模型归属

四个条目:

| id | 引擎 | 文件 | 字节 |
|---|---|---|---|
| `edge-llama-qwen3.5-0.8b-q4_k_m` | Edge AI | `Qwen3.5-0.8B-Q4_K_M.gguf` | 532,517,120 |
| `cactus-qwen3.5-0.8b-int4` | Cactus | `qwen3.5-0.8b-int4.zip` | 572,752,875 |
| `edge-llama-qwen3.5-2b-q4_k_m` | Edge AI | `Qwen3.5-2B-Q4_K_M.gguf` | 1,280,835,840 |
| `cactus-qwen3.5-2b-int4` | Cactus | `qwen3.5-2b-int4.zip` | 1,327,893,436 |

两个引擎都自带模型目录,不能让项目下载器再留一份副本。

**Edge AI(GGUF)**

- 模型族:`ModelType.qwen35`(枚举注释明确覆盖 Qwen3.5/3.6/3.8,
  用 `enable_thinking` 模板参数切思考,不做 `/no_think` 软开关)。
- 下载与激活是同一个调用:`install()` 幂等,已安装且来源相同时不重新下载,
  只把它设为 active。所以「选卡 → 激活」也走这条:

  ```dart
  await FlutterEdgeAi.installModel(
    modelType: ModelType.qwen35,
    fileType: ModelFileType.gguf,
  )
      .fromNetwork(mirrorUrl, filename: m.slug, expectedSize: m.sizeBytes)
      .withProgress((p) => onProgress(p / 100))
      .install();
  ```

  镜像顺序 `hf-mirror.com` → `huggingface.co`;第一个成功即止。
- 就绪:`FlutterEdgeAi.isModelInstalled(m.slug)`(参数是含扩展名的文件名)。
- 删除:`FlutterEdgeAi.uninstallModel(m.slug)`。
- 加载:`FlutterEdgeAi.getActiveModel(maxTokens: 2048)` → `openChat`。
- 只装主 GGUF,不装 `mmproj-*.gguf`(Qwen3.5 是多模态,纯文本对话不需要视觉塔)。
- 文件由 Edge AI 持有,**不再**写入 `<app support>/models/llm/`。
- 切到另一个已安装的 Edge 模型:再调一次 `install()`,幂等激活,不下载。
  `expectedSize` 只在文件缺失或尺寸不符时触发下载;同来源同尺寸不会触发
  「替换 active 模型文件」的 `StateError`。

**Cactus**

只用 Cactus 的 FFI 层,不用 `CactusLM`。

`CactusLM.generateCompletion` / `generateCompletionStream` 每次调用都执行
`await Supabase.getModel(model)` 取量化值,失败才回退 `ModelCache`;该请求没有
超时,遇到黑洞网络会挂到内核 SYN 重试上限。`CactusLM` 的 `initializeModel` 还会
无条件 `Telemetry.init`(内部会尝试 `registerDevice`)。这两点对国内离线场景
都不可接受。

`CactusContext`(`package:cactus/src/services/context.dart`)是纯 Dart FFI +
isolate,源码里不引用 `Supabase` 或 `Telemetry`。所以直接用它:

```dart
final (handle, initMessage) = await CactusContext.initContext(modelDir, 2048);
final result = await CactusContext.completion(handle, messages, params, 4);
final streamed = CactusContext.completionStream(handle, messages, params, 4);
// streamed.stream 是 token 流;streamed.result 在结束时给出完整 CactusCompletionResult
```

`initContext` 返回 `(int?, String)`:handle 为 `null` 即失败,`initMessage` 是原因。

- 量化值由我们显式传 `4`(int4 权重),不经过网络。
- 只导入 `package:cactus/src/services/context.dart` 与 `package:cactus/models/types.dart`。
  不导入 `package:cactus/cactus.dart`,因此 `CactusLM`、`Supabase`、`Telemetry`、
  ObjectBox 都不进编译图,设备注册和日志上报不可能发生。
  `bindings.dart` 的 `DynamicLibrary.open` 是顶层 `final`(惰性初始化),
  不调用 `CactusContext` 就不会加载原生库,非 Android 平台不会在导入时抛错。
- 模型目录固定 `<documents>/models/<slug>/`(`getApplicationDocumentsDirectory`,
  与 `<app support>` 不是同一根),与 Cactus 的默认约定一致。
- 下载:项目自己的镜像循环(`hf-mirror.com` → `huggingface.co`)拉 zip,
  用 `archive` 的 `ZipDecoder` **从文件流式解压**到该目录(0.8B 573MB / 2B 1.33GB,
  不能整块读进内存;现有 `extractArchiveMembers` 只用于 33MB 的 tar.bz2,不复用)。
- 就绪:`<documents>/models/<slug>/` 存在且至少一个文件非空。
- 删除:递归删除该目录。
- 加载:`initContext` 在 isolate 内跑,首次加载约数百毫秒;handle 缓存到 backend。
  `dispose` / 切换模型时调 `CactusContext.freeContext(handle)`。
- 补全:`ChatMessage(content:, role: 'system'|'user'|'assistant')`,
  `CactusCompletionParams(model: m.slug, temperature:, maxTokens: 768)`。

代价:依赖 `package:cactus/src/...` 私有路径。`cactus` 精确锁 `1.3.0`,
升级时先跑通第 7 节的验证门。

### 4.5 下载队列与激活

`model_bootstrap.dart`:

- `requiredModelChannels` 不变,仍返回卡片 id 集合。
- `ModelBootstrap.ensure` 增加可选 `Map<String, String> modelByChannel`。
- `_run` 对 `local-llm` 用 `modelByChannel['local-llm']` 调
  `isLocalLlmModelDownloaded` / `downloadLocalLlmModel`,其余走现有
  `isOnDeviceModelDownloaded` / `downloadOnDeviceModel`。
- `downloadLocalLlmModel` 返回实际字节数,`api.reportModelDownloaded(cardId, bytes)`
  的卡片 id 不变(后端行仍按卡片 id 记账)。

`provider_cards_page.dart`:

- `_load()` 的 ready 计算:`local-llm` 用 `isLocalLlmModelDownloaded(选中模型)`,
  其余仍用 `isOnDeviceModelDownloaded(c.id)`。
- `_load()` 末尾「已在磁盘就上报」的循环:`local-llm` 上报该模型
  `sizeBytes`(从 `kLocalLlmModels` 取),其余仍取 `kOnDeviceModelSizeBytes`。
- `_bootstrapModels()` 从 `_draft.accounts` 构造 `modelByChannel`,
  只传 `local-llm` 的选中模型。选中值为空时用 `kLocalLlmModels.first`,
  与路由/下拉的「Default = 首项」规则一致(否则会下载一个用户没选的模型)。
- `_setModel('local-llm', ...)` 只改草稿。选中值变化时先从 `_modelReady`
  移除该卡,保存后由 `_load()` 按新模型重算;否则旧模型就绪会误放行新模型。
- `deleteLocalLlmModel` 与现有 `deleteOnDeviceModel` 同形,供测试与后续存储管理
  入口使用。当前卡片页没有删除模型的 UI,本次不新增。

卡片激活语义不变:`requiresModel` 未满足 → 卡不激活 → 路由链跳过,不报错。

### 4.6 删除 llama.cpp 自维护产物

- `app/pubspec.yaml`:删 `llama_cpp_dart: 0.9.0-dev.12`;加
  `cactus: 1.3.0`(精确锁版,见 4.4)、`flutter_edge_ai: ^2.8.0`、
  `flutter_edge_ai_llama: ^0.2.0`。
- `app/pubspec.yaml` 增加 llamadart 原生运行时选择(必须写在应用自己的 pubspec,
  依赖里的 `user_defines` 不传播):

  ```yaml
  hooks:
    user_defines:
      llamadart:
        llamadart_native_runtimes: [llama_cpp]
  ```

- 删除 `app/android/app/build.gradle` 中关于旧 AAR 的注释(L199-202)。
  仓库没有 `app/android/app/libs/` 目录,也没有 AAR 引用。
- `minSdkVersion` 保持 29(`flutter_edge_ai_llama` 的 Android 地板是 API 28)。

### 4.7 初始化时机

`FlutterEdgeAi.initialize(inferenceEngines: const [LlamaEngineProvider()])`
在**第一次调用任何 Edge AI API 前**懒执行一次,包括 `isModelInstalled`
(卡片页 `_load()` 会调它,而 core 要求先 initialize 才能可靠读安装记录)。
不是 `main()`:未选 Edge 模型时只注册 provider,不加载权重。

`CactusContext` 不需要全局初始化,首次 `initContext` 即加载原生库。

## 5. 失败与回退

| 情况 | 行为 |
|---|---|
| 模型未下载 | `LlmException('on-device llm model not downloaded …')`,路由链跳过该卡 |
| 引擎初始化失败 | `LlmException('on-device llm: …')`,链上落到云端卡 |
| Cactus 目录存在但 `initContext` 返回空 handle | 删除该目录并报下载失败,提示重新下载 |
| Edge AI 安装校验失败 | `ModelValidationException` → 卡片页提示下载失败,不留半成品记录 |
| 未知模型 id | 回落到 `kLocalLlmModels.first`,回复里回报实际模型 |

不新增 fail-open 路径;沿用现有 `requiresModel` 门控。

## 6. 测试

单元 / 组件(hermetic):

- `local_llm_models_test.dart`:`localLlmModel` 解析(含未知 id)、四个条目的
  id / slug / sizeBytes 非空且唯一、`kLocalLlmModels` 与
  `provider_catalog.dart` 的 `staticModels['llm']` 顺序和集合都一致。
- `local_llm_surface_test.dart`:前缀分派到正确 backend(构造时可注入假 backend 工厂),
  `stripThink` 在两条路径都生效,未知 id 回落。
- `model_bootstrap_test.dart`:`modelByChannel` 只影响 `local-llm`。
- `provider_cards_page_test.dart`:标签改为 `本地 LLM (端侧)`;
  选中模型变化后该卡就绪态重置。
- `tools/flutter_backend/test/provider_test.dart`:模型 id 改为新值。

真机(Android,`integration_test/` 或手工,记录到测试计划):

- 四个模型各下载一次、各生成一次;删除走 `deleteLocalLlmModel` 的测试入口。
- 飞行模式下 0.8B 与 2B 都能推理(Edge 走本地文件,Cactus 走本地目录)。
- 在 4GB 与 8GB 机型各跑一次 2B,确认 `initContext` 的失败路径是
  `LlmException` 而不是进程被杀。

## 7. 验证门(实现前必须先确认)

这些是会改变实现的未知项,按顺序验证:

1. **16 KB 页对齐**:`llamadart` 0.20.1 与 `cactus` 1.3.0 打包的
   `libllama.so` / `libggml*.so` / `libcactus*.so` 是否满足 Android 15+ 的
   16 KB 页要求。单个引擎不满足就删掉它对应的两个条目;两个都不满足则本次
   替换不成立,回到 `llama_cpp_dart` 方案。
2. **Qwen3.5 架构与思考开关**:`llamadart` 0.20.1 内置的 llama.cpp 能否加载
   `Qwen3.5-0.8B-Q4_K_M.gguf` 与 `Qwen3.5-2B-Q4_K_M.gguf`(Qwen3.5 是 2026-02
   的架构,晚于部分 llama.cpp 发布)。还要确认两件事:
   (a) 模板的 `enable_thinking` 默认值,以及 llamadart 能否显式传 `false`;
   (b) Cactus 的 int4 权重是否也走同一模板。若默认开思考且无法关闭,
   `maxTokens: 768` 会被推理块吃光,`stripThink` 后回复为空。
   不能加载则降到 `Qwen3-1.7B` 或换 `ggml-org` 的 GGUF。
3. **2B 内存**:2B Q4/int4 在 4GB 与 6GB 机型上 `initContext` / `getActiveModel`
   是否返回可用的 handle,还是 OOM 杀进程。杀进程则从 catalog 删掉 2B 两档,
   只留 0.8B。
4. **Cactus zip 布局**:两个 zip 解压后的文件结构是否被
   `cactusInit(<documents>/models/<slug>)` 接受(是否有需要剥掉的一层目录)。
   不匹配则在解压时调整目录层级。
5. **`CactusContext` 可用性**:`package:cactus/src/services/context.dart` 的
   `initContext` / `completion` / `completionStream` 在 1.3.0 上可直接调用,
   且不触发任何网络。若上游把 FFI 层挪走,退路是锁旧版或改用 `CactusLM`。
6. **`llamadart` 原生运行时在 CI/本机构建通过**:`hooks.user_defines` 生效,
   `flutter build apk --debug` 成功。
7. **`flutter_edge_ai_llama` 0.2.0 与 `llama_cpp_dart` 移除后的构建**:
   确认没有残留的 `libllama.so` 冲突。

## 8. 迁移与回滚

- 已下载的 `<app support>/models/llm/qwen3-0.6b-q4_k_m.gguf` 不再被读取。
  `_load()` 首次执行时若发现该文件则删除(378MB 孤儿);`isLocalLlmModelDownloaded`
  对 Edge 模型查 Edge AI 的安装记录,旧文件不会让卡片误判为已就绪。
- 已选 `qwen3-0.6b-q4_k_m` 的用户,其 `selectedModels['llm']` 不再匹配
  `staticModels`;`_modelRow` 的 `value` 计算已把不匹配的选中值降级为空串
  (回落到首项),无需数据迁移。
- 模型换代(Qwen3-0.6B → Qwen3.5-0.8B)意味着所有用户都要重新下载一次
  约 530MB。这是换代的固有成本,不是本设计的额外代价。2B 是可选,不自动下载。
- 回滚:还原 `pubspec.yaml` 与 `app/android/app/build.gradle` 的注释即可;
  `local-llm` 卡定义与 surface 的改动都在应用侧,后端契约未动。

## 9. 风险

| 风险 | 影响 | 缓解 |
|---|---|---|
| Cactus `src/` 是私有路径,无兼容承诺 | 升级 `cactus` 可能编译失败 | 精确锁 `1.3.0`;升级前跑验证门 5 |
| Cactus 模型目录在 documents 而非 app support | 备份/清理策略不同 | 文档记录;删除走 `deleteLocalLlmModel` |
| `flutter_edge_ai_llama` 的 Android 资格仅「模拟器 gate + Pixel 8a 诊断」 | 真机行为未全面验证 | 真机测试门;不达标就只保留 Cactus |
| `flutter_edge_ai` 要求 Flutter 3.44 / Dart 3.12 | 工具链 | `pubspec.lock` 已是 `dart >=3.13` / `flutter >=3.44` |
| 两个引擎都在 APK 里带原生库 | 包体积 | 仅 Android;后续可评估按 ABI/产品风味拆分 |
| Cactus int4 zip 解压需 573MB(0.8B)/ 1.33GB(2B)临时空间 | 低存储设备失败 | 解压到目标目录、失败时清空;错误提示走现有下载失败文案 |
| 2B 需要约 1.4GB 权重常驻内存 | 4GB 机型可能 OOM 或被杀 | 默认 0.8B;2B 显式选择;验证门 3 在 4GB/6GB 真机跑 |
| Qwen3.5 默认开思考 | `maxTokens: 768` 被推理块吃光,回复为空 | 验证门 2 确认能否传 `enable_thinking: false`;不能则提高 `maxTokens` 到 1536 |
| 模型从 0.6B 涨到 0.8B | 下载 +136MB、KV/内存 +~30% | 0.8B 是当前最小档;低端机仍走云端卡 |

## 10. 验收

1. `local-llm` 卡下拉出现四个条目,标签为 `本地 LLM (端侧)`,默认 0.8B Edge。
2. 选 `edge-llama-qwen3.5-0.8b-q4_k_m`:下载 → 激活 → 聊天本地生成。
3. 选 `cactus-qwen3.5-0.8b-int4`:同上;飞行模式下仍能生成。
4. 选任一 2B 条目:同上;4GB 机型不崩溃,内存不足时给出下载/初始化失败提示。
5. 在 Edge 两个模型间来回切换:不重新下载,只激活。
6. `deleteLocalLlmModel` 的单测删除后 `isLocalLlmModelDownloaded` 为 false,
   路由链跳过 `local-llm`。
7. `grep -r llama_cpp_dart` 无结果;`app/android/app/libs/` 不存在或为空。
8. `bash test.sh` 通过;`make preflight` 通过。
9. 云端卡仍可回退:`local-llm` 未就绪时聊天走云端,不报错。
