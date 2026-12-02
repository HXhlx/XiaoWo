# 端侧真机实测 · 第二轮（2026-12-02）

适用分支：`windows-zh-adapt`
对应第一轮：`docs/test-plans/2026-12-01-on-device-real-device.md`

## 1. 范围

本轮针对 2026-12-02 的一批修复与新增：

- 本地版隐私文案改为「数据留在本设备」（`consentDataMessageLocal`）。
- Android 应用显示名改为「小蜗」。
- 供应商卡片合并为单张「本地模型」卡，本地引擎与工具集中下载。
- 聊天在无语言模型路由时给出明确提示（`providerRequired`）。
- 本地引导后续步骤支持返回上一页。
- 新增真实 VLM：`/v4/listen` 接收 `image_chunk`，经云端 VLM 或本地 llama.cpp（GGUF + mmproj）生成场景描述；照片按会话存储。
- 本地模型根目录改为 `Z:\models\xiaowo`（Windows）并统一子目录；`XIAOWO_MODELS_DIR` 可覆盖。
- Windows 桌面：修复 pnpm 10 下 pi-mono chalk 解析与设备基准 Windows 支持。

## 2. 环境

| 载体 | 标识 | 说明 |
|---|---|---|
| phone（K80 Pro） | `4d618bfd` | USB；VLM 权重侧载目标机 |
| phone2（K40） | `192.168.31.149:5555` | 无线；引导、文案、品牌、供应商分组 |
| tablet（Pad 2 Pro） | `flute` 无线 | Android 16 |
| win | hx-ARB33P | Windows 11；pnpm 10.15.1（corepack） |

构建：`flutter build apk --debug --flavor dev`，`OMI_LOCAL_FORK=true`、`OMI_EMBEDDED_BACKEND=true`、`OMI_APP_PROFILE=local_dev`。首版 APK sha256 `b6dd53c8af8b27ad7d5748b6e7bac0ee8ac49fb080546529d33c5b7a6f91fd10`。

## 3. 结果

### 3.1 已修复项复测

| 用例 | 结果 | 证据 | 说明 |
|---|---|---|---|
| 隐私文案（第一轮缺陷 #2） | Pass | `k40-A1-privacy-new.png` | 新文案：「小蜗在您的设备上运行……默认保存在本设备……只有启用云端供应商后才发送」。 |
| 品牌名（第一轮缺陷 #3） | Pass | `k40-brand-permission.png` | 麦克风权限弹窗显示「小蜗 Dev」，不再是「Omi Dev」。dev 后缀保留为风味标识。 |
| 聊天无 LLM 提示（第一轮缺陷 #1） | Pass（文案） | `k40-A11-chat-guide.png` | 发送 `hello` 后显示「尚无已激活的供应商支持此项服务。」，不再是通用服务器错误。 |
| 聊天提示可操作性 | 发现 | `k40-A11-error-click.png` | 点击错误气泡无跳转；文案只陈述原因，未提供「打开供应商卡片」入口。 |
| 本地模型卡分组 | Pass | `k40-A1-local-card-open.png` | 单卡内分组：语音转文字 / 文字转语音 / 语言模型 / 嵌入 + 说话人分离 / 降噪 / 唤醒词 / 标点，均显示下载状态。 |
| 引导返回 | Pass | `k40-A1-back-to-provider.png` | 声纹页点返回回到供应商页，`localOnboarding/step` 从 2 回到 1。 |
| 引导完成（跳过声纹） | Pass | `k40-A1-step3.png` | `onboardingCompleted=true`、`permissionsCompleted=true`，进入首页。 |
| 模型自动排队下载 | Pass | 设备目录 `files/models/{diar,kws,tts}` | 全新引导期间本地卡自动下载 diar/KWS/TTS，无需逐卡操作。 |

### 3.2 VLM（新增功能）

| 用例 | 结果 | 证据 | 说明 |
|---|---|---|---|
| 照片帧通路 `/v4/listen` | Pass | `vlm_ws_probe.dart` 输出 | 两段 `image_chunk` 正确重组；收到 `photo_processing` 与 `photo_described`，socket 不中断。 |
| 云端 VLM 路由 | Not run | — | 无云端供应商密钥；路由链为空时按设计丢弃照片并回「没能生成描述。」。 |
| 本地 VLM（llama.cpp mtmd） | **Fail** | `k80-vlm-logcat.txt` | 权重已侧载到 `files/models/vlm/edge-llama-qwen3.5-0.8b-q4_k_m.gguf` + `.mmproj.gguf`（737MB）。调用抛出 `MultimodalException: mtmd_tokenize failed: rc=2 (preprocessing error)`。PNG 截屏、缩放 JPEG、448×448 JPEG、64×64 合成图四种输入均复现，排除尺寸/格式。 |
| 本地 VLM 权重当文本 LLM | **Pass** | `k80-local-llm-chat.txt` | 同一份 Qwen3.5 0.8B GGUF 走 `llm` 能力：`POST /v2/messages` 返回 SSE 流式，首问「用一句话介绍你自己。」输出「我是小蜗，一个专注于无障碍场景的随身对话与记忆助手。」。实现改动：`_findModelFile` 与 `_ensureEngine` 同时接受 `vlm/<id>.gguf`，不再要求 `llm/` 下有副本。 |
| 本地 LLM 回答质量 | 观察 | `k80-local-llm-chat.txt` | 「二加三等于几？只回答数字。」返回 `6`，0.8B Q4 模型算术不可靠，属模型能力限制，非链路缺陷。 |
| 本地 LLM 思考过程泄漏 | **发现** | `k80-local-llm-chat.txt` | 部分提示下模型输出未加 `<think>` 标签的英文「Thinking Process:…」推理段落；`stripThink` 只处理 `<think>…</think>`，英文思考直接进入回复。 |
| 照片随会话返回 | 部分 | `vlm_ws_probe.dart` 输出 | 照片按 `photos:<conversation_id>` 存储；探测使用的会话 id 无对应会话行，`GET /v1/conversations/<id>` 返回 404，照片成为孤儿。现有单测 `a stored photo is returned with the conversation` 覆盖有会话时的路径。 |

失败细节（`k80-vlm-logcat.txt`）：

```
[vlm-probe] local scene failed for edge-llama-qwen3.5-0.8b-q4_k_m:
LlmException: on-device vision: LlamaLibraryException: MultimodalException:
mtmd_tokenize failed: rc=2 (preprocessing error)
```

模型存在时 `describeSceneOnChain` 会先尝试全部 `edge-llama-*` 多模态 id，异常被静默吞掉；视觉路由为空时再丢弃照片。该路径没有任何用户可见或日志可见的诊断（本轮临时加入打印才定位；已回退）。

### 3.3 构建与静态检查

| 项 | 结果 | 说明 |
|---|---|---|
| 新 VLM 代码编译 | **Fail → 已修复** | 首轮构建报 `local_llm_surface.dart:148 Type 'Uint8List' not found` 与 `on_device_surfaces.dart:217 getTemporaryDirectory isn't defined`。测试中补 `dart:typed_data` 与 `path_provider` 导入后构建通过。 |
| 后端 VLM 单测 | Pass | `dart test test/scene_vision_test.dart`，4/4：图片重组、多模态模型选择、socket 描述、照片随会话返回。 |
| `dart analyze`（flutter_backend） | Pass（1 warning） | `scene_vision.dart:5 unused import 'dart:typed_data'`。 |
| Windows `pnpm build:win` | Pass（第二次）/ Flaky（第一次） | 第一次报 `ENOENT ... out\main\pi-mono-extension\index.ts`；原命令重跑通过：chalk 修复生效、NSIS 安装包生成、`verify-packaged-main` PASS。两次均未改代码，判定为偶发时序问题。日志 `win-build.log`、`win-build2.log`。 |
| Windows 打包版启动 | Pass | `win-launch.png`：打包版启动进入中文三步引导（「小蜗该怎么称呼你？」）。 |
| Windows lifecycle e2e | Pass | `pnpm test:e2e:lifecycle` 4/4：二次启动、隐藏启动、标题栏、最大化恢复。日志 `win-lifecycle-e2e.log`。 |
| Windows 安装包品牌 | 发现 | 产物仍为 `Omi-for-Windows-Setup-1.0.35.exe`，安装包/可执行名未改「小蜗」。 |

## 4. 缺陷清单（本轮）

1. **本地 VLM 无法出结果**：`mtmd_tokenize rc=2 (preprocessing error)`。**已修复（2026-12-03）**。根因：`llama_cpp_dart 0.9.0-dev.12` 绑定缺陷——构造 `mtmd_input_text` 时从不赋 `text_len`（calloc 归零恒为 0），llama.cpp b10182 `mtmd_tokenizer` 按长度语义读出空串，0 marker 对 1 bitmap 触发构造器 throw，`mtmd_tokenize` catch-all 返回 rc=2；Dart 侧把 rc≠1 一律错标 "preprocessing error"。失败点在文本层、先于一切图像解码，故四种输入全部同败；纯文本链路绕过 mtmd 故正常。修复：vendored 包 `app/packages/llama_cpp_dart`（`dependency_overrides` 指向，版本 `0.9.0-dev.12+xw.1`）在 `multimodal_context.dart` 两处 cascade（evalChunks :158、tokenize :253）补 `..text_len = utf8.encode(prompt).length`。K80 真机验证（`adb forward tcp:56751 tcp:46751` + `vlm_ws_probe.dart`）：448×448 生产图、64×64 合成图均出 `photo_described`、`discarded:false`，描述内容正确。证据：`.agent-artifacts/real-device-20261202/` 本轮日志。次生处理：`local_llm_surface.dart:182` 加 `imageMaxTokens: 1024` 钳制，防 1080×2400 大图约 2500+ 图像 token 撑爆 nCtx=2048（否则 eval 阶段报 `mtmd_helper_eval_chunks failed`）。
2. **本地视觉失败无诊断**：`describeSceneOnChain` 的本地分支 `catch (_) {}` 静默吞异常，照片只落「没能生成描述。」；真机排障必须临时改代码。
3. **照片孤儿**：会话 id 不存在时照片写入 `photos:<id>` 但无法通过任何 GET 读取；`from-segments` 会新建随机 id，不认客户端 id，照片无法迁移到新会话。
4. **聊天提示不可操作**：文案已明确，但没有跳转供应商卡片的入口。
5. **Windows 打包偶发 ENOENT**：同一条 `build:win` 命令第一次失败（`pi-mono-extension/index.ts` 缺失），第二次通过。需在 CI 上观察是否复现；若复现，检查 `electron-vite build` 清理 `out/` 与 `bundle-pimono-extension.mjs` 的时序。
6. **Windows 安装包品牌未改**：`Omi-for-Windows-Setup`、`omi-windows.exe`。
7. **VLM 代码首版不能编译**（已由测试补齐导入）：`Uint8List` 缺 `dart:typed_data`，`getTemporaryDirectory` 缺 `path_provider`。
8. **VLM 权重不能直接用于文本聊天**：原 `_findModelFile`/`_ensureEngine` 只认 `llm/<id>.gguf`，侧载在 `vlm/` 的多模态权重即使支持文本也会报「模型未下载」。测试中已改为一并接受 `vlm/<id>.gguf`。
9. **未加标签的思考过程泄漏**：模型输出英文 `Thinking Process:` 段落时，`stripThink` 不剥离，直接显示给用户。

## 5. 未完成项

- 声纹 3 句录入、前台/后台唤醒、录音中不触发：需真人发声。
- 本地 LLM 回答质量：0.8B Q4 算术不稳（2+3=6），需换更大模型或接受该限制。
- 云端 VLM：无供应商密钥。
- Windows W2–W5、W8：打包已通过，UI 与同步用例尚未执行。

## 6. 证据

目录：`.agent-artifacts/real-device-20261202/`

关键文件：

- `k40-A1-privacy-new.png`、`k40-brand-permission.png`、`k40-A11-chat-guide.png`
- `k40-A1-local-card-open.png`、`k40-A1-back-to-provider.png`、`k40-A1-step3.png`
- `k80-vlm-logcat.txt`、`vlm_ws_probe.dart`、`vlm-probe.jpg`
- `win-build.log`、`win-pack2.log`、`win-lifecycle-e2e.log`
- `apk-sha256.txt`
