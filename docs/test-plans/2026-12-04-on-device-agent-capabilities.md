# 端侧 agent 能力真机实测（2026-12-04）

适用分支：`windows-zh-adapt`
前序：`docs/test-plans/2026-12-01-on-device-real-device.md`、`docs/test-plans/2026-12-02-second-round.md`

## 1. 范围

本轮针对 2026-12-04 落地的一批 agent 能力（`tools/flutter_backend` + `app`）：

- **MCP 客户端**：`POST /v1/apps/mcp` 连接外部 MCP 服务器，`initialize` + `tools/list`，
  注册为 app（`chat_tools` + `external_integration.mcp_server_url`，`apps.card` 持久化）。
- **MCP 服务端**：`POST /v1/mcp` JSON-RPC（initialize / tools/list / tools/call）。
- **对话工具循环**：`/v2/messages` 里已启用 MCP 工具由后端**服务端代调**（无 `tool:` 帧）。
- **connectors/synthesize**：`POST /v1/connectors/synthesize` LLM 提炼 `{memories,tasks,profile}`。
- **ObjectBox 向量索引**注入（`MemoryVectorIndex` → HNSW，缺失时 cosine 回退）。
- 后端测试 185 全绿（`dart analyze` 无问题）。

## 2. 环境

环境标识（USB 序列号、局域网地址、主机）以 `${VAR}` 占位，真实值在本地
`real-device.env`（gitignored）；模板见 `real-device.env.example`。

| 载体 | 标识 | 说明 |
|---|---|---|
| phone（K40） | `${PHONE_USB_SERIAL}`（USB）；wifi 时 `${PHONE_WIFI_ADB}`（Android 13） | USB 为准 |
| tablet（flute） | `${TABLET_USB_SERIAL}`（USB）；wifi 时 `${TABLET_WIFI_ADB}`（Android 16） | USB 为准 |
| host（Linux） | `${USB_HOST}`（`${USB_HOST_USER}@`） | 假 MCP 服务器 `127.0.0.1:8765`；`adb reverse tcp:8765`（USB ffs） |

构建：`flutter build apk --flavor dev --debug`，`--dart-define=OMI_APP_PROFILE=local_dev`、
`OMI_EMBEDDED_BACKEND=true`、`OMI_API_BASE_URL=http://10.0.2.2:8100/`。
APK sha256：初测 `6e64ba4b…72525376f1`；SSE 缓冲修复后 `382f2635…94e56122fb`
（build/app/outputs/flutter-apk/app-dev-debug.apk）。

**构建阻塞与修复**：pub cache 在 C 盘时 `mcumgr_flutter` 的 wire-gradle-plugin 报
`'other' has different root`（跨盘 `relativePath`，Gradle 8.14.2 / AGP 8.11.1）。
修复：`PUB_CACHE=D:\tools\pub-cache`（与工程同盘），`dart pub get` 后构建通过（381.6s）。

端侧 LLM 权重：`Z:\models\xiaowo\llm\qwen3-0.6b-q4_k_m.gguf`（396,705,472 B）推至
`files/models/llm/`（`adb push` → `run-as cp`）。激活：`PUT /v1/provider/settings`
（local-llm 账户 + 路由）+ `POST /v1/provider/model {id:local-llm}`。

## 3. 结果

### 3.1 基线与安装

| 用例 | 结果 | 证据 | 说明 |
|---|---|---|---|
| 双设备安装 | Pass | `Success`×2 | 同 APK 覆盖装 `com.friend.ios.dev` |
| 冷启动 embedded backend | Pass | logcat `main: embedded local backend at http://127.0.0.1:<port>`；`GET /v1/health` 200 | 手机 42105/38431/41049（每次重启随机端口），平板 34025 |
| `adb forward` 后主机可达 | Pass | `/v1/health` `{"status":"ok"}`×2 | 平板 34025、手机 42105 |

### 3.2 MCP 客户端（注册外部 MCP 为 app）

| 用例 | 结果 | 证据 | 说明 |
|---|---|---|---|
| `POST /v1/apps/mcp` 注册主机假 MCP | Pass | `{"app_id":"efb1fc27…","requires_oauth":false,"tools_count":1,"tool_names":["weather"]}` | 经 `adb reverse tcp:8765`，设备后端 → 主机 fake MCP（Streamable HTTP + `mcp-session-id` 握手） |
| `GET /v1/apps/{id}` 完整卡片 | Pass | 卡含 `chat_tools:[{name:weather, parameters:{…city}}]` + `external_integration.mcp_server_url` + `status:approved/enabled:true` | 客户端 `GeneratedMcpAddServerResponse`/`GeneratedApp` 可解码 |
| `GET /v1/apps` 列表含注册卡 | Pass | 手机/平板列表均含 `category:external` 条目 | `_apps()` 合并注册卡 |
| 平板同套 | Pass | `{"app_id":"77832d9d…","tool_names":["weather"]}`；列表 `[会议纪要, 小蜗管家, 天气网关Pad]` | |
| 注册失败路径 | Pass | 主机 MCP 关停后注册报 `{"error":"无法连接…"}`，无残留卡 | fail-open |

### 3.3 MCP 服务端（`POST /v1/mcp`）

| 用例 | 结果 | 证据 |
|---|---|---|
| `initialize` | Pass | `{"protocolVersion":"2025-11-25","serverInfo":{"name":"xiaowo","version":"0.1.0"}}` |
| `tools/list` | Pass | get_memories/search_memories/get_conversations/search_conversations/get_action_items |
| `tools/call get_memories` | Pass | `{"content":[{"type":"text","text":"没有找到相关记忆。"}],"isError":false}` |
| `tools/call search_memories`（写入记忆后） | Pass | `"1. 真机测试：用户喜欢喝绿茶"` |

### 3.4 对话与工具循环

| 用例 | 结果 | 证据 | 说明 |
|---|---|---|---|
| `/v2/messages` SSE（无工具） | Pass | 流式 `data:` 增量 + `message:`/`done:` | 本地 qwen3-0.6b |
| **MCP 工具端到端**（服务端代调） | **Pass** | 模型输出 `{"tool":"weather","arguments":{"city":"北京"}}` → 后端调主机 MCP → 回复「北京晴朗，温度24°C。」 | 无 `tool:` 帧（设计如此）；重装后回归同闭环 |
| `/v2/chat/completions` 非流 + tools | Pass | `tool_calls:[{id:"1",function:{name:weather,arguments:"{\"city\":\"Beijing\"}"}}]` + `finish_reason:"tool_calls"` | 工具协议解析真机通过 |
| `/v2/messages` + `device_tools` | **Pass（根因 A 修复后）** | `data:`+`tool:` 帧实时送达（237 B park 期间落盘），模拟客户端回传被受理（`{"status":"ok"}`） | 原缺陷 #1 根因 A（SSE 缓冲）已修；根因 B（引擎停摆）见 §4 |

### 3.5 记忆与向量

| 用例 | 结果 | 证据 | 说明 |
|---|---|---|---|
| `POST /v3/memories` 写入 | Pass | `{"id":"14e3b78e…","content":"真机测试：用户喜欢喝绿茶"}` | |
| `memory/search?query=绿茶` | Pass | 命中该条 | 需 URL 编码；裸中文经 shell 传参乱码（见 §4.3） |
| `memory/vector/search` | N/A | 空结果 | 手机未下载 `local-embed` 模型，记忆无 embedding——cosine/HNSW 无输入，属预期非缺陷 |
| ObjectBox HNSW | 未验证 | 无日志噪声、无 crash | 向量索引打开失败时静默回退 cosine；无 embed 模型时无数据可索引 |

### 3.6 持久化 / 重启 / 重装

| 用例 | 结果 | 证据 | 说明 |
|---|---|---|---|
| app 冷重启持久化 | Pass | force-stop→start 后：MCP 卡仍在（`category:external`）、记忆仍在（绿茶）、`active llm=[local-llm]` | `apps.card`/settings/SQLite 全留 |
| **重装用例** | **Pass** | `pm uninstall`→install→冷启动：数据清零（external app=0，memories=[]）→ 重新激活+注册+侧载模型 → MCP 端到端再次闭环（「北京晴朗，温度24°C。」，`re1.out`） | 重装清私有目录含模型文件，需重推 |
| **设备 reboot 用例（K40）** | **Pass** | `adb reboot`→`sys.boot_completed=1`→USB transport 自动回归→冷启动：backend 起来、MCP 卡持久、`active llm=[local-llm]`、模型文件持久 → **重启后 MCP 端到端再闭环**（`rb1.out`：`{"tool":"weather","arguments":{"city":"北京"}}` →「北京今天晴朗，温度24°C。」） | reverse 经 USB ffs（`UsbFfs tcp:8765`），假 MCP 跑在 `${USB_HOST}` |
| **设备 reboot 用例（平板）** | **Pass** | reboot 后冷启动 backend 42547、`/v1/health` 200、MCP 卡持久（`category:external`） | 首次 `am start` 报 Activity not exist 为开机竞态，重试即起 |

### 3.7 connectors/synthesize

真机未执行（macOS/Win 桌面端功能，本轮手机/平板无调用入口）。后端单测 4/4 覆盖
（完整 shape、空 items 短路、散文空结果、LLM 失败 fail-open）。见
`tools/flutter_backend/test/connector_synthesis_test.dart`。

## 4. 缺陷清单（本轮）

1. **`/v2/messages` + `device_tools` 挂起——双根因，A 已修复**。
   - **根因 A（SSE 输出缓冲，已修复并真机验证）**：shelf 的 `IOServer` 默认
     保留 dart:io `HttpResponse.bufferOutput=true`，SSE 帧全部憋在 socket 缓冲区
     直到流关闭才 flush。设备工具轮 park 在 `awaitResult` 等客户端回传——`tool:`
     帧永远到不了客户端，客户端无帧可回 → 死锁到 180 s 超时。此前所有「能通」的
     SSE 用例（weather 等）只是流走完 close 时整体 flush，文件内容无法区分逐帧
     到达。修复：两处 SSE Response（`/v2/messages`、`/v2/chat/completions` stream）
     加 `context: {'shelf.io.buffer_output': false}`；工具轮改 `complete()` 全文
     重放（同时规避 thinking 模型 `stripThinkStream` 长 think 段扣流）。真机验证
     （K40，APK `382f2635…`）：`data:`+`tool:` 帧实时送达（237 B 落盘于 park 期间），
     模拟客户端 POST result 返回 `{"status":"ok"}`，环回闭合。
   - **根因 B（vendored llama_cpp_dart 引擎级停摆，未修）**：部分工具轮 prompt
     （round-2 含工具结果的组合）使 `generate` 永不返回——进程 CPU TIME+ 冻结
     （25 s→115 s 仅 +0.3 s 计算时间）、无 DoneEvent，引擎被毒化直到 app 重启
     （后续请求一律 `LlamaLibraryException: another generate is already in flight`）。
     同引擎下 `/v1/memories/extract`、`/v2/chat/completions`、无工具对话均正常，
     排除路由层。缺陷位于 `app/packages/llama_cpp_dart`（AAR）或其 nBatch/nCtx
     使用，需单独排查。
2. **无线 adb 不越 reboot（环境，已解决）**：MIUI 无线 adb（tcp 5555 / 无线调试 TLS）
   不越重启。初测在 Windows 侧走 wifi adb，reboot 后两设备失联。**修正**：设备实际
   USB 直连 **`${USB_HOST}`**（Linux 主机，`adb` 在 `/usr/bin/adb`），
   USB transport（K40=`${PHONE_USB_SERIAL}`、平板=`${TABLET_USB_SERIAL}`）越 reboot
   自动回归，reboot 用例经 `ssh ${USB_HOST_USER}@${USB_HOST} adb …` 全部跑通
   （见 §3.6）。经验：reboot 用例必须在设备 USB 所连的主机上跑 adb。
3. **adb shell 中转中文 JSON 乱码**：`curl -d '{…中文…}'` 经 Git Bash→adb→设备
   shell 三层后 `text must not be empty`（乱码）。规避：请求体 push 成文件
   `-d @file` 或 `--data-urlencode`。非产品缺陷，测试脚本注意项。
4. **手机 vector search 无 embedding 输入**：`local-embed` 模型未下载时记忆无
   向量，语义搜索空。按设计降级（关键词搜索可用）；要在真机验 HNSW 需先下载
   bge 模型。

## 5. 未完成项

- 缺陷 #1 根因 B：vendored llama_cpp_dart（`app/packages/llama_cpp_dart`）引擎在
  工具轮 round-2 prompt 上 generate 停摆（CPU 冻结、无 DoneEvent、毒化引擎），
  需 AAR 层排查；后端/路由侧已无可做的修复。
- 真实 app UI 内的 device_tools 全链路（dispatcher 弹联系人授权/选择）——需真人
  操作设备；服务端环回已由模拟客户端验证。
- ObjectBox HNSW 真机检索：需 `local-embed` 模型 + embedding 回填。

## 6. 证据

目录：`.agent-artifacts/real-device-20261204/`

- `fake_mcp_server.py` — 假 MCP（weather 工具，返回「北京晴 24°C」）；`${USB_HOST}`
  侧副本 `/tmp/fake_mcp_server.py`
- `probe_messages.sh`、`probe_agent.sh`、`full_client_loop.sh`、`body_dt.json` —
  设备侧探针脚本与请求体（`full_client_loop.sh` 模拟客户端完整环回）
- 设备侧 `/data/local/tmp/*.out` — SSE 原始帧（`rb1.out`/`final.out`/`full.out` 关键
  输出已摘录进 §3/§4）
- `.phone_port` — 手机后端端口记录

关键摘录（`re1.out`，重装后 MCP 端到端）：

```
data: {"tool": "weather", "arguments": {"city": "北京"}}
data: 北京今天晴朗，温度24°C。
done: eyJpZCI6IjM5Y2UzYjRh…（message JSON base64）
```
