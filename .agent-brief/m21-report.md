# M21 — 本地 LLM 上下文分档抬升 + 聊天 token 预算管理

分支 `feat/m21-llm-context-budget`（基线 `origin/xiaowo-main` @ `4374217e8c5`）。
单 PR，不合并。相关既有工作：M20（app/ 蓝牙命名+Pigeon）、ci-seeded-store-lane（.github），冲突面仅限 app/lib/local_backend/。

## 0. 先说结论

- **上下文按模型分档**：注册表每条目带 `contextSize`（0.8B 两引擎 4096，2B 两引擎 8192），surface 按解析出的模型取该档，引擎初始化与预算使用同一个窗口。
- **聊天 token 预算管理（核心）**：surface 侧按保守启发式估 token，留 ≥25% 安全余量，历史**从最旧开始**裁剪；system 与当前用户消息永不丢弃；裁剪时打一条不含内容的日志。
- **发现一个此前未被记录的事实**：Edge 引擎（`flutter_edge_ai_llama`）此前实际只有 **768 token** 的上下文窗口 —— Edge AI 的 `getActiveModel(maxTokens:)` 参数语义是**上下文窗口（输入+输出）**，不是回复上限，而代码把它当成了回复上限在传（`maxTokens=768`）。`EdgeLlmBackend.contextSize` 字段是 **dead field**（声明了 2048，从未被读取）。这比简报里"Edge 2048"的描述更严重，是本次溢出缺陷的主因。
- **KV cache 量化**：llamadart 有 `cacheTypeK/cacheTypeV`（f16/q8_0/q4_0），但**两条文本引擎都没有暴露该开关**（Edge 插件的 Dart API 无 `type_k/type_v`；Cactus 的 `initContext` 只有 modelPath + contextSize）。因此**本轮不启用**，只报告收益与前置条件（见 §4）。
- **内存账本**：0.8B@4096 的 KV cache 约 **48 MiB**，2B@8192 约 **96 MiB**（两档 KV 完全相同，因为两档注意力几何一致）；6GB 机型结论见 §5。
- **测试**：`flutter test test/unit/local_backend/` 全绿（65 个用例，含新增 14 个预算用例 + 5 个分档/裁剪用例）；analyzer ratchet 零新增；格式已按 `dart format --line-length 120` 归一。

## 1. 分档表

| 注册表条目 | 引擎 | 档位 | contextSize | 回复上限 | 提示词可用预算（估） | KV cache (f16) |
|---|---|---|---|---|---|---|
| `edge-llama-qwen3.5-0.8b-q4_k_m` | Edge AI llama.cpp | small | 4096 | 768 | 2496 | 48 MiB |
| `cactus-qwen3.5-0.8b-int4` | Cactus int4 | small | 4096 | 768 | 2496 | 48 MiB |
| `edge-llama-qwen3.5-2b-q4_k_m` | Edge AI llama.cpp | large | 8192 | 768 | 5568 | 96 MiB |
| `cactus-qwen3.5-2b-int4` | Cactus int4 | large | 8192 | 768 | 5568 | 96 MiB |

改动前后的窗口对比（**关键**）：

| 引擎/模型 | 改前实际窗口 | 改前 KV | 改后窗口 | 改后 KV |
|---|---|---|---|---|
| Edge 0.8B | **768**（`getActiveModel(maxTokens: 768)`，该参数即窗口） | 9 MiB | 4096 | 48 MiB |
| Edge 2B | **768** | 9 MiB | 8192 | 96 MiB |
| Cactus 0.8B | 2048（`initContext(dir, 2048)`） | 24 MiB | 4096 | 48 MiB |
| Cactus 2B | 2048 | 24 MiB | 8192 | 96 MiB |

即：Edge 路径此前 **从未** 拿到过 2048，聊天提示词（人设 ~80 + 工具协议 800–1500 + 召回 5 条 + 20 条历史）几乎必然超过 768 —— 这就是"带工具聊几轮必爆"的根因。Cactus 路径有 2048，同样不够。

模型原生窗口远大于此：GGUF 元数据 `qwen35.context_length = 262144`。分档不是模型限制，是**手机 KV cache 预算**的限制（§5）。

## 2. 裁剪算法与余量

实现：`app/lib/local_backend/local_llm_budget.dart`（新文件，纯函数，无平台依赖，可单测）。调用点：`OnDeviceLlmSurface.complete/stream`（`app/lib/local_backend/local_llm_surface.dart`），云端卡路径（`LlmClient`）未动。

### 2.1 估 token（保守启发式）

```
非 ASCII（全宽/CJK/假名/谚文/emoji）≈ 1 token/字符
ASCII ≈ 4 字符/token（向上取整）
每条消息 +4 token（chat template 的 role 标记与分隔符开销）
```

两个引擎都没有向 app 暴露可用的 tokenizer：Edge 侧走 `flutter_edge_ai_llama`（其 token 计数在插件内部，不外露），Cactus 的 tokenizer 在 native 里。故采用启发式 + 安全余量，而不是引擎 tokenizer。

### 2.2 预算

```
inputBudget = contextSize - maxTokens          // 先给回复留出位置
usableTokens = floor(inputBudget * 0.75)       // 至少 25% 安全余量（kPromptSafetyMargin）
```

- 4096 档：`(4096-768)*0.75 = 2496`
- 8192 档：`(8192-768)*0.75 = 5568`
- 窗口小于回复上限时退化为 `contextSize*0.75`，且恒 ≥1 token。

### 2.3 裁剪规则

1. **保护集（永不丢弃）**：全部 `role == 'system'` 的消息（router 把人设、工具协议、召回片段合并进这一条 system），以及**最后一条 user 消息**（当前用户消息）。
2. **可裁剪集**：其余全部消息（历史 user/assistant 轮次，以及工具循环里 router 追加的 assistant 工具调用 / user 工具结果）。
3. **裁剪顺序**：从**最旧**开始丢，丢到估算值 ≤ `usableTokens` 为止；保留消息的相对顺序不变。
4. **保护集本身就超预算**时（system 巨大或工具结果巨大）：**不丢 system、不丢当前问题**，照常下发，并把 `over_budget=true` 记进日志。此时由引擎自己报错（Edge 会抛"rendered prompt fills the context"），app 不静默截断用户问题。

工具循环的语义细节：router 在工具轮之间追加的"工具 X 返回: …"是 **user 角色**，因此它就是"最后一条 user 消息"，落在保护集里；本轮的用户问题在它前面一条，属于可裁剪历史中最新的两条，只有预算极紧时才会被丢。这一点在 §7 的 B19 清单里单列了一条真机验证。

### 2.4 日志（不含内容）

```
[local-llm] budget model=edge-llama-qwen3.5-0.8b-q4_k_m context=4096 dropped=3 est_tokens=2493 usable=2496 over_budget=false
```

只有模型 id、窗口、丢弃条数、估算 token、可用预算、是否超预算；没有任何消息文本、片段或 key。走 `debugPrint`（app 既有的日志约定，不新增 `avoid_print` 计数）。

## 3. 改动清单

| 文件 | 改动 |
|---|---|
| `app/lib/local_backend/local_llm_models.dart` | `LocalLlmModel` 新增必填 `contextSize`；新增 `kLocalLlmContextSmall=4096` / `kLocalLlmContextLarge=8192`；四条注册项按尺寸分档 |
| `app/lib/local_backend/local_llm_budget.dart` | **新增**：`estimateTokens`、`messageRole`、`LlmPromptBudget`（预算+裁剪）、`LlmPromptFit`（裁剪结果） |
| `app/lib/local_backend/local_llm_backends.dart` | `createLocalLlmBackend`/两个 backend 的 `contextSize` 改为可空、缺省取模型档位；Edge 的 `getActiveModel(maxTokens:)` 改传**窗口**（此前误传回复上限=768） |
| `app/lib/local_backend/local_llm_surface.dart` | 文本路径改用模型档位；`contextSize` 更名 `visionContextSize`（视觉路径保持 2048 不变）；`complete/stream` 增加预算裁剪 + 日志 |
| `app/test/unit/local_backend/local_llm_budget_test.dart` | **新增**：估 token、预算余量、裁剪规则 14 个用例 |
| `app/test/unit/local_backend/local_llm_surface_test.dart` | fake backend 记录收到的提示词；新增 5 个分档/裁剪用例 |
| `app/test/unit/local_backend/local_llm_models_test.dart` | 新增分档与"backend 以模型档位创建"用例 |

未改动：`ProviderRouter` / `LlmSurface` / `ProviderSettings` 的任何签名；`tools/flutter_backend` 全部（router、chat、provider_router、llm_client 一行未动）；批处理管线（笔记/记忆/总结）逻辑不变；视觉路径（`describeImage` / `_visionEngineFor`）尺寸与钳制不变；CI 门禁不变。

## 4. KV cache 量化结论（可选项，结论：不做）

| 引擎 | 暴露的 KV 量化开关 | 结论 |
|---|---|---|
| Edge AI llama.cpp（`flutter_edge_ai` 2.9.3 + `flutter_edge_ai_llama` 0.2.2） | 无。`getActiveModel` 的参数里没有 `type_k/type_v`；插件内部也不转发 | **不可用** |
| Cactus（`package:cactus` 1.3.0） | 无。`CactusContext.initContext(modelPath, contextSize)` 只有两个参数，量化参数只作用于**权重**（int4），不是 KV | **不可用** |
| llamadart 0.20.8（app 里只用于**视觉**路径） | 有：`ModelParams.cacheTypeK/cacheTypeV`（`f16`/`q8_0`/`q4_0`），前提是开 flash attention | 有能力，但视觉路径本轮明确不动 |

llama.cpp 的 FFI 层本身有 `llama_context_default_params.type_k/type_v`（llamadart 的 `bindings.dart` 里可见），所以"能做"与"能通过插件配置"是两件事。按简报"不为此改架构"的要求：**本轮不启用**，只在真机验证清单里留一条（若上游插件后续暴露该参数，可直接接）。

若启用（q8_0）的收益（本架构，24 层 / 6 个 full-attention 层 / 2 KV heads / head_dim 256）：

| 窗口 | KV (f16) | KV (q8_0, ≈1.06 B/元素) | 节省 |
|---|---|---|---|
| 2048 | 24 MiB | ~12.8 MiB | ~11 MiB |
| 4096 | 48 MiB | ~25.5 MiB | ~22.5 MiB |
| 8192 | 96 MiB | ~51 MiB | ~45 MiB |

## 5. 内存账本

### 5.1 架构事实（读自两个 GGUF 的元数据，非推测）

`Qwen3.5-0.8B-Q4_K_M.gguf` / `Qwen3.5-2B-Q4_K_M.gguf` 的 `general.architecture = qwen35`，共同参数：

```
qwen35.block_count            = 24      (层数)
qwen35.full_attention_interval= 4       (每 4 层一个 full-attention 层 ⇒ 24/4 = 6 层有 KV cache)
qwen35.attention.head_count   = 8       (Q heads)
qwen35.attention.head_count_kv= 2       (KV heads)
qwen35.attention.key_length   = 256     (每 head 的 K 维)
qwen35.attention.value_length = 256     (每 head 的 V 维)
qwen35.embedding_length      = 1024 (0.8B) / 2048 (2B)
qwen35.context_length        = 262144  (原生窗口)
qwen35.ssm.*                 : 18 个 SSM(gated-delta-net) 层，state_size=128, group_count=16, inner_size=2048
```

关键点：这是 **混合架构**（6 层 full attention + 18 层 SSM），**只有 6 层产生 KV cache**，且两档（0.8B / 2B）注意力几何完全一致 ⇒ **两档 KV 占用相同**，差别只在权重与 embedding 宽度。

### 5.2 KV cache 估算

```
每 token 每 full-attention 层 = n_kv_head × head_dim × 2(K,V) = 2 × 256 × 2 = 1024 元素
f16 → 2048 B/层/token；× 6 层 = 12,288 B/token = 12 KiB/token

窗口 2048 → 24 MiB    窗口 4096 → 48 MiB    窗口 8192 → 96 MiB
```

SSM 递归状态（与窗口无关的常数项）：按 `group_count(16) × head_dim(128) × state_size(128) = 262144 元素/层` 估，18 个 SSM 层合计 **9 MiB（f16）– 18 MiB（f32）**；conv state 每层仅数 KB，可忽略。该项是按 GGUF 的 SSM 参数推导的估算，llama.cpp 的实际布局待真机核对。

### 5.3 各档总占用（峰值估算）

| 档位 | 权重（常驻） | KV (f16) | SSM 状态 | llama.cpp 计算缓冲（估） | 合计 |
|---|---|---|---|---|---|
| Edge 0.8B @4096 | 508 MiB | 48 MiB | 9–18 MiB | 150–300 MiB | **0.70–0.87 GiB** |
| Cactus 0.8B @4096 | 546 MiB | 48 MiB | 9–18 MiB | 150–300 MiB | **0.74–0.91 GiB** |
| Edge 2B @8192 | 1222 MiB | 96 MiB | 9–18 MiB | 250–450 MiB | **1.54–1.75 GiB** |
| Cactus 2B @8192 | 1266 MiB | 96 MiB | 9–18 MiB | 250–450 MiB | **1.58–1.80 GiB** |

（权重取注册表 `sizeBytes`；计算缓冲为 llama.cpp 在该尺寸下的常见量级估算，需真机 `dumpsys meminfo` 校准。）

### 5.4 6GB 机型结论

- **0.8B 档（默认）**：总占用约 0.8 GiB，其中 KV 48 MiB。6GB 机型（有 1.5–3 GB 可用给应用）**宽裕**；4GB 机型也可行，这正是注册表把 0.8B 放第一位、默认的原因。
- **2B 档**：总占用约 1.6–1.8 GiB。6GB 机型**可行但偏紧**（系统 + 微信等常驻进程后仍有余量，但一次批量推理的峰值 + 多模型共存需要真机确认）；4GB 机型**不推荐**，应留在 0.8B 档。
- 相对改前：Edge 路径 KV 由 9 MiB（768 窗口）升到 48/96 MiB，**换来 5.3–10.7 倍的提示词空间**；Cactus 由 24 MiB（2048）升到 48/96 MiB。换来的是"聊天不再溢出"，代价是 39–87 MiB 常驻内存——相对权重是小量。
- 触顶场景：两个大模型不会同时常驻（surface 切模型时 `dispose()` 旧 backend），但**视觉塔与文本引擎可同时驻留**（`describeImage` 另开一路 llamadart 引擎，窗口仍是 2048，KV 24 MiB）。2B 文本 + 视觉塔并存 ≈ 1.8–1.9 GiB，6GB 可承受，4GB 危险。

## 6. 测试证据

```
$ flutter test test/unit/local_backend/
00:22 +75: All tests passed!

$ flutter test --dart-define=OMI_DEV_CONTROLS=1 test/spine
02:32 +138: All tests passed!
```

新增/改动的用例：

- `local_llm_budget_test.dart`（新，14 例）：空串 0 token；ASCII 4 字符/token 向上取整；全宽字符 1 token/字符；中英混排；估算不低于 len/4；4096/768 → 2496、8192/768 → 5568；各档余量 ≥25%；窗口小于回复上限仍有预算；能装下时原样下发；**最旧先裁**；**system 与当前问题永不丢**；只有 system 时整条保留并报 overBudget；空提示词；尾部 assistant 属历史可裁；router 追加的"工具 X 返回"落在保护集。
- `local_llm_surface_test.dart`（+5 例）：0.8B 档裁剪历史且 system/当前问题原样保留、被保留的是**最新**那段历史；同一提示词在 2B 档不触发裁剪；stream 路径与 complete 同样裁剪；装得下时原样下发；视觉窗口仍是 2048。
- `local_llm_models_test.dart`（+2 例）：四条注册项的档位与尺寸对应（4096/8192）；`createLocalLlmBackend(model)` 以模型档位创建（两个引擎都验）。

日志实证（测试输出里可见的那一行）：

```
[local-llm] budget model=edge-llama-qwen3.5-0.8b-q4_k_m context=4096 dropped=3 est_tokens=2493 usable=2496 over_budget=false
```

静态检查：`app/scripts/analyze_ratchet.sh` → `Analyzer ratchet passed.`（零新增；为此日志用 `debugPrint` 而非 `print`，不占用 `avoid_print` 基线额度）。格式：`dart format --line-length 120` 已归一（仓库约定 120 列）。

未跑：真机（无连接设备，按简报"不动连接的手机"）；app 全仓其余套件（`test/unit` 其它目录、`test/widgets`、`test/providers`）与本次改动无交集，未逐个跑。

## 7. B19 真机验证建议清单

按优先级排列；每条都写明"看什么"，便于直接在真机 logcat 上取证。

1. **Edge 0.8B 溢出回归（核心）**：下载 `edge-llama-qwen3.5-0.8b-q4_k_m`，在聊天里连开工具（搜索对话 / 搜索记忆 / 设备工具）聊 ≥8 轮。
   - 期望：不再出现 "rendered prompt fills the context" / 引擎拒答；每轮都有回复。
   - logcat 抓 `[local-llm] budget`：`dropped>0` 说明裁剪生效，`over_budget=false` 说明保护集装得下。
2. **Edge 2B 档**：同上，`context=8192 usable=5568`。期望同一对话下 `dropped` 明显小于 0.8B 档，或为 0。
3. **Cactus 两档**：0.8B / 2B 各跑一遍同一脚本，确认 `initContext` 的窗口与日志里的 `context=` 一致（引擎与预算必须是同一个窗口）。
4. **答案质量**：裁剪发生的那一轮，确认模型仍回答**当前**问题（不是更早的历史问题）；工具调用仍能拿到工具结果（`工具 X 返回:` 那条在提示词里）。
5. **内存**：用 `adb shell dumpsys meminfo <包名>` 在“加载模型后空闲”与“长对话后”各采一次，PSS 增量对照 §5 的 KV 预测（4096 → +48 MiB 量级，8192 → +96 MiB 量级）。偏差 >30% 时回填本报告。
6. **峰值**：2B 档 + 一次视觉推理（照片 burst）叠加，采样峰值 RSS，确认 6GB 机型不被 LMK 杀掉、4GB 机型给出可接受的降级（建议 4GB 机型默认锁 0.8B）。
7. **视觉路径未回归**：照片 burst 场景的描述质量与改前一致（窗口仍是 2048，`imageMaxTokens` 钳制未动）。
8. **批处理管线未回归**：录一段对话让笔记/记忆/总结跑完，logcat 里**不应**出现 `[local-llm] budget` 的 `dropped>0`（管线提示词很小，不该触发裁剪）。
9. **超预算兜底**：构造一个工具结果极大的回合（例如 `read_screen` 返回超长 JSON），确认 `over_budget=true` 被记录，且系统提示与当前问题**没有**被静默丢弃（答案仍围绕当前问题）。
10. **KV 量化（条件项）**：若上游 `flutter_edge_ai_llama` 后续暴露 `type_k/type_v`，再按 §4 的收益表接 q8_0 并复测第 5、6 条。

## 8. 风险与回退

| 风险 | 说明 | 回退 |
|---|---|---|
| Edge 窗口从 768 → 4096/8192 后 KV 常驻 +39–87 MiB | 6GB 可承受，4GB 需注意 | 把注册表档位调回 2048 即可，裁剪逻辑不受影响 |
| 启发式估 token 与引擎真实计数有偏差 | 靠 25% 余量 + 裁剪日志兜底 | 调 `kPromptSafetyMargin`（单一常量） |
| 工具循环里"当前问题"被当作历史裁掉 | 只在预算极紧时发生，且 `over_budget` 会记录 | 需要时可把 router 的工具结果前缀做成显式标记 |
| Edge AI 的 `maxTokens` 语义被误读 | 本次已按上游源码（`interface.dart` 文档 + `llama_engine_provider.dart` 的 `contextSize: config.maxTokens`）核对 | — |

回退粒度：单文件 revert 即可（`local_llm_budget.dart` 新增 + 三处改动），无数据库/持久化/协议变更，无兼容面。