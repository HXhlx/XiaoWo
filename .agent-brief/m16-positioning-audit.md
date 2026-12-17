# M16 — 小蜗定位审核报告

| 项 | 值 |
|---|---|
| 日期 | 2026-12-17 |
| 基准 | `origin/xiaowo-main` `9424a720d87`（HEAD 与 origin 双向 0 提交） |
| 分支 | `docs/m16-requirements-positioning-audit`（从最新 `origin/xiaowo-main` 开出，单 PR，**不合并**） |
| 范围 | 小蜗移动端定位合规性审核（**只读审计**，未改任何生产代码/测试/CI/门禁） |
| 配套需求表 | [docs/requirements/xiaowo-mobile-requirements.md](../docs/requirements/xiaowo-mobile-requirements.md)（75 条需求，18 符合 / 21 部分 / **27 违背** / 7 未实现 / 2 待验证） |

## 摘要（一句话）

**小蜗的定位门控目前 100% 建立在一个编译期常量 `OMI_LOCAL_FORK` 之上，且仓库内 14 个出包入口里只有 1 个命令行入口带对 define——门控在代码里存在，在构建里经常不生效；被门控遮住的付费面、集成面、硬件依赖、云依赖绝大多数是「隐藏」而非「移除」，并且存在 3 处真正的「门控缺失」（小蜗构建中直接可见可达）。**

四个最该先做的动作：

1. **M14 收口构建身份**——这是根因，别的都建立在它上面（详见 b 节）。
2. **关掉创作者收款路径**（`creatorPayouts`）——这是**唯一的真·门控缺失的付费面**，小蜗构建里可见可点，会真打 `v1/stripe/*` / `v1/paypal/*`。
3. **把「数据不出设备」从「用户选了端侧 STT 才不出」改成「小蜗构建恒不出」**——现在默认配置下手机麦录音**自动上传**。
4. **删集成/智能体面**——不仅是隐藏菜单行，启动时还会打 `v1/integrations/*` 与 `v1/task-integrations`。

---

## 0. 审计方法与口径

### 0.1 方法

- 只读遍历：`app/lib/**`、`app/android/**`、`app/ios/**`、`tools/flutter_backend/**`、`app/pubspec.yaml`、`app/scripts/**`、`.github/workflows/**`、`codemagic.yaml`、`product/**`、`docs/superpowers/**`。
- 逐条回到源文件确认行号（不以 grep 输出为准）。
- 与真机证据交叉验证：`~/xw-test-refresh/runs/B16/report.md`、`B17/report.md`（阶段材料，不在本仓库）。
- 外部对照：`~/xw-test-refresh/kit/RULES.md`（机主裁定）、`~/xw-test-refresh/evidence/real-device-b15/scripts/build.sh`（已知良品构建配方）。

### 0.2 门控三分类（本报告的核心判读口径）

小蜗的所有定位门控都源于 app/lib/env/local_fork.dart:5：

    const bool localFork = bool.fromEnvironment('OMI_LOCAL_FORK');

这是**编译期常量**（默认 `false`）。因此：

| 分类 | 定义 | 风险 |
|---|---|---|
| **门控缺失** | 没有任何隐藏逻辑，小蜗构建里**直接可见/可达** | 立即可见，优先级最高 |
| **门控依赖构建 define** | 隐藏成立的前提是构建时烤入 `OMI_LOCAL_FORK=true` | **漏传即全部失效**；当前 14 个出包入口中只有 1 个带对 |
| **门控与构建无关** | 真实运行时判断（服务端字段 / 常量 false / 平台判定） | 稳定 |

> 全仓 `app/lib` 内 `localFork` 共 **44 处**引用，**无一处**是运行时条件。

### 0.3 本次验证到的一个关键事实（独立佐证协调者说法）

交办说明称「B17 APK 缺 `OMI_LOCAL_FORK=true`」。本次**在代码层与真机证据两侧独立验证了该结论**：

- **代码层**：`app/lib/mobile/mobile_app.dart:59-63` 表明 `localFork=true` 时首启渲染的是 `LocalForkOnboardingFlow`（3 步：隐私 → 供应商卡片 → 主人声纹，`app/lib/pages/onboarding/local/local_fork_onboarding_flow.dart:80-118`），**没有语言页、没有姓名页、没有配对页**。
- **真机层**：B16/B17 报告 §4 记录的引导序列是「语言选择 → 选简体中文 → 使用说明 → 配对/找设备页 → 蓝牙列表 → 首页」，即**上游 Pocket 流程**（`app/lib/pages/onboarding/variants/pocket/pocket_onboarding_flow.dart:52-70`，含 `kPrimaryLanguagePage=3`、`kProvidersPage=4`、`kPairingPage=5`）。
- **结论**：该装机**确实未带 `OMI_LOCAL_FORK=true`**（若带了，B16 的 O1 语言页与 O3 配对页根本不会出现）。同时 O7「内嵌后端」通过（`/v1/health` 返回 ok），说明该构建**带了 `OMI_EMBEDDED_BACKEND=true` 但漏了 `OMI_LOCAL_FORK=true`**——这正是最危险的组合（见 b.5 组合 E）。

---

## a. 违背 / 泄漏清单

### a.1 支柱一：纯本地、无硬件

| # | 违背项 | 分类 | 证据 file:line | 影响 |
|---|---|---|---|---|
| A1 | **默认配置下手机麦录音自动上传** | 门控缺失 | `app/lib/backend/preferences.dart:865`（`autoSyncOfflineRecordings` 默认 **true**）+ `app/lib/providers/sync_provider.dart:572-575`（`autoUploadEnabled: !useCustomStt && autoSyncOfflineRecordings && …`） | 「数据留在设备」在默认路径下不成立 |
| A2 | 「音频不出设备」硬闸依赖**用户选的 STT 路由**，与构建身份无关 | 门控缺失 | `app/lib/services/wals/mobile_standard_batch.dart:222` + `app/lib/services/capture/capture_composition.dart:343` + `app/lib/backend/preferences.dart:849`；硬闸本身 `app/lib/services/wals/local_wal_sync.dart:3632` | 只有用户手动选了「此手机」端侧 STT 才不出设备 |
| A3 | **端侧 LLM 默认链是云** | 门控缺失 | `tools/flutter_backend/lib/src/provider_settings.dart:203-212`（`fallbacks: ['modelscope','siliconflow','unisound','xfyun']`，注释 `:188-190`「端侧 LLM 保持 opt-in，云卡是默认聊天路径」） | 「云端模型 API 不是前置」在 LLM 上不成立 |
| A4 | **KWS 有模型无功能** | 未实现 | `app/lib/local_backend/sherpa_kws_surface.dart:22-113` 无生产调用方；`app/lib/backend/preferences.dart:982-983` 只落盘；spec 要求的 `app/lib/services/wake/wake_word_listener.dart` **不存在** | 唤醒词 =「有模型无功能」 |
| A5 | **后台连续录音强制要求 pendant BLE** | 门控缺失 | `app/lib/services/capture/capture_controller.dart:2995`（`'[BackgroundMode] enable rejected — no device with native BLE route'`） | 与「无硬件」定位直接冲突 |
| A6 | 手机端实时采集已废弃，只剩批量通道 | 门控缺失 | `app/lib/services/capture/capture_composition.dart:90-97`（`@Deprecated('Conversation capture uses wearable audio.')`） | 手机只能批量、不能实时 |
| A7 | **BLE 桥与设备服务无条件启动** | 门控缺失 | `app/lib/main.dart:330-342`、`app/lib/services/services.dart:66-69`、`app/lib/providers/device_provider.dart:74,1125,1166,1225,1274-1275,1424-1425` | 无硬件时仍扫描/重连，耗电且违反「纯本地」 |
| A8 | **公网连通性探测**（prod profile 必走公网分支） | 门控缺失 | `app/lib/services/connectivity_service.dart:190-197`（`one.one.one.one` / `captive.apple.com`），条件 `privateProbe && base.host != 'api.omi.me'`，prod profile 下 `privateProbe=false` | 「纯本地」在网络层不成立 |
| A9 | **`localFork=true + EMBEDDED_BACKEND=false` 无任何拦截** | 门控缺失 | `app/lib/main.dart:256`（`if (kEmbeddedLocalBackend)`）与 `:302`（`if (localFork)`）互不约束；prod flavor 基址 `https://api.omi.me/`（`app/lib/env/env.dart:8`、`app/lib/env/environment_profile.dart:33`） | 会以 `local-dev-user` 身份向远程 API 发全部请求 |
| A10 | Firebase 概念残留在配置层 | 门控缺失 | `app/lib/env/env.dart:10-18,139,167-175`、`app/lib/env/environment_profile.dart:10,12,18,20,26,28,34,36`、`app/lib/startup/local_dev_reachability.dart:31-49` | SDK 已删但环境层仍假装有账号体系 |
| A11 | 手机麦克风装载与开关都依赖 define | 门控依赖构建 define | `app/lib/services/capture/capture_composition.dart:400`、`app/lib/pages/settings/settings_groups.dart:238,248` | 漏传 define 时手机麦能力**整个消失** |
| A12 | 端侧 STT 默认是系统识别器，且「离线」只是提示 | 部分 | `tools/flutter_backend/lib/src/provider_settings.dart:205`、`app/lib/local_backend/system_asr_surface.dart:14-98`、`app/android/app/src/main/kotlin/com/friend/ios/a11y/SystemAsrPlugin.kt:150`（仅 `EXTRA_PREFER_OFFLINE=true`，未用 API31+ `createOnDeviceSpeechRecognizer`） | 是否真离线**待验证**（需真机抓包） |

**结论**：纯本地这一支柱在**默认路径**上不成立（A1/A3/A9），在**硬件无关**上不成立（A5/A6/A7）。

### a.2 支柱二：软件本身免费

| # | 违背项 | 分类 | 证据 file:line | 影响 |
|---|---|---|---|---|
| B1 | **创作者收款（Stripe Connect / PayPal）路径在小蜗构建里可见可点** | **门控缺失** | `creatorPayouts` 不在 `localForkHiddenDestinations`（`app/lib/pages/settings/settings_search_index.dart:57-66`）→ `app/lib/pages/settings/settings_destinations.dart:139-140` → `app/lib/pages/payments/payments_page.dart:16,26-30`（initState 直接拉 `getPaymentMethodsStatus()`）→ `app/lib/pages/payments/stripe_connect_setup.dart:17,220`（`https://stripe.com/connect-account/legal`）；入口行 `app/lib/pages/settings/developer.dart:401-407`；端点 `app/lib/backend/http/api/payments.dart:11,30,46,65,85,106,125` | **本报告最严重的单点**：真打支付服务 |
| B2 | 计费端点客户端整套常驻 | 门控缺失 | `app/lib/backend/http/api/payment.dart:24,111,188,251,268,309,342`；调用方法 `app/lib/providers/usage_provider.dart:922,952,982,1012`（**方法体内无任何 localFork 判断**） | 取消订阅/升级/创建结账/客户门户都还在 |
| B3 | 套餐/用量/推荐页面整套常驻 | 门控依赖构建 define | `app/lib/pages/settings/usage_page.dart:36-56,443,649-724`、`app/lib/pages/referral/referral_page.dart:46,157`、`app/lib/pages/settings/widgets/plans/plan_display_name.dart:10-27`、`app/lib/models/plan_storefront.dart:9-45`、`app/lib/models/subscription.dart:13-24` | 仅隐藏入口，逻辑全在 |
| B4 | **启动即拉订阅** | 门控缺失 | `app/lib/core/app_shell.dart:447` → `v1/users/me/subscription`（`app/lib/backend/http/api/users.dart:729`）；另有 `app/lib/pages/home/plan_refresh_on_resume.dart:40` | 免费构建每次启动都问云端要套餐 |
| B5 | 推荐返利活动默认开启 | 门控缺失 | `app/lib/backend/http/api/referrals.dart:11`（`OMI_MOBILE_REFERRAL_CAMPAIGN` 默认 **true**）、`:16,150` | 返利面没被关掉，只是没入口 |
| B6 | 付费/试用墙组件与购买 CTA 在包内 | 门控依赖构建 define | `app/lib/pages/home/page.dart:182`、`app/lib/pages/on_device/free_cap_sheet.dart:10,70-73`（`l10n.upgradeToPro`）、`app/lib/pages/on_device/on_device_at_cap_sheet.dart:13`、`app/lib/widgets/freemium_switch_dialog.dart:41,51,88,143`、`app/lib/pages/home/widgets/payment_issue_row.dart:47`、`app/lib/pages/home/widgets/quiet_payer_row.dart:45` | 留一个 define 缺口就全部复活 |
| B7 | 付费 l10n 全语言全量保留 | 门控缺失 | `upgrade`/`paywall*`/`referral*`/`subscription*`/`plansAndBilling`/`payment*`/`premiumMinutes*` 在 **49 个 ARB + 49 个生成文件**中同时存在 | 包体积 + 文案面清理 |
| B8 | **无 invariant 约束「小蜗不售套餐」** | 未实现 | `product/invariants/README.md:48-74`（24 条）无一条相关 | 没有守门人，未来任何人可再加付费面 |
| B9 | 过期实验文档误导后续 agent | 门控缺失 | `product/experiments/onboarding-trial-paywall-after-connect.md`（自称「code is in the app, dormant」但读取方已删，见 `product/feature-flag-registry.md:556`）、`product/experiments/paywall-variant.md`（描述的 `PaywallRouter`/`PlansSheet` 已不存在） | 被当成待实现规范 |
| B10 | 公平使用/限流配额面未定性 | 待验证 | `app/lib/pages/settings/fair_use_page.dart:64,168-201`、`app/lib/pages/settings/usage_page.dart:485-540`、`app/lib/backend/http/api/users.dart:1140` | 非付费但属配额，需产品定性 |
### a.3 支柱三：提供本地模型

| # | 违背项 | 分类 | 证据 file:line | 影响 |
|---|---|---|---|---|
| C1 | **已批准的 LLM 换代 spec 完全未落地** | 未实现 | spec `docs/superpowers/specs/2026-12-02-on-device-llm-engine-replacement-design.md`（状态：已批准）；实际 `app/pubspec.yaml:142,155-156` 仍是 `llama_cpp_dart: 0.9.0-dev.12`（vendored）；`app/lib/local_backend/local_llm_models.dart` 不存在；`app/lib/local_backend/local_llm_surface.dart:95` 仍是单实现 `qwen3-0.6b-q4_k_m`；`tools/flutter_backend/lib/src/provider_catalog.dart:195-198` 标签仍是「本地 LLM (llama.cpp)」 | 端侧 LLM 停留在 20 个月前的 0.6B |
| C2 | 4 个多模态模型 id 暴露但**无下载器** | 门控缺失 | `tools/flutter_backend/lib/src/provider_catalog.dart:201-206`、`tools/flutter_backend/lib/src/model_profile.dart:24-27`；下载代码缺失（`app/lib/local_backend/local_llm_surface.dart:78-90,158-170` 只读路径） | 用户选了必然失败 |
| C3 | 两套端侧 ASR 模型体系并存，后一套不在任何卡片上 | 部分 | 卡片体系 `app/lib/local_backend/on_device_models.dart:44-61`；转录页体系 `app/lib/services/on_device/asr_model_catalog.dart:91-156`（Parakeet v3≈670,835,804 B / SenseVoice 237,431,441 B / Whisper small≈375,485,327 B），且下载走 huggingface.co **未走 hf-mirror**（`:6`） | 用户找不到、也不走镜像 |
| C4 | 卡片下载**无磁盘余量/体积上限校验** | 门控缺失 | `app/lib/local_backend/model_bootstrap.dart:69-89` → `app/lib/local_backend/on_device_models.dart:186-260`；余量校验只在转录页 `app/lib/pages/settings/transcription_settings_page.dart:1419-1428,1546-1555` | 低存储设备下载失败才知 |
| C5 | 卡片下载无断点续传 | 部分 | `app/lib/local_backend/on_device_models.dart:246-262`（逐镜像重下、失败删半成品）vs 转录页有（`app/lib/services/on_device/sherpa_on_device_model.dart:26,365-395`，HTTP Range + SHA-256 + 退避） | 大模型下载体验差 |
| C6 | **模型删除无任何 UI 入口** | 未实现 | `deleteOnDeviceModel`（`app/lib/local_backend/on_device_models.dart:306-315`）全 app 无调用方 | 无法释放磁盘 |
| C7 | 两套模型根目录 | 部分 | `<app support>/models/`（`on_device_models.dart:334-352`）vs `<app support>/models/sherpa/<id>/`（`sherpa_on_device_model.dart:106-107,242-250`，同一时刻只留一个） | 双份占用 |

> **符合项**：卡片下载与激活链路本身健康（`app/lib/pages/settings/provider_cards_page.dart:26-73,854-898,902-947`、`tools/flutter_backend/lib/src/provider_router.dart:65-97`，**无付费档/权益/账号校验**）；说话人嵌入与分离在端侧成立（`app/lib/local_backend/sherpa_voiceprint_surface.dart:15-62`、`sherpa_diarization_surface.dart:17-74`、`local-diar` 卡）；包内资产仅 5.6 MB，**不含大模型**（`app/assets/`，最大 `silero_vad.onnx` 2.2 MB）。

### a.4 支柱四：复用系统已有功能

| # | 违背项 | 分类 | 证据 file:line | 影响 |
|---|---|---|---|---|
| D1 | 系统 TTS 与 sherpa 神经 TTS 并存 | 部分 | `app/lib/local_backend/on_device_surfaces.dart:189-241`（`FlutterTts`）vs `app/lib/local_backend/sherpa_tts_surface.dart:28-75`（VITS Melo，60,568,022 B） | 重复造轮子 + 双份模型 |
| D2 | 集成/竞品/他牌硬件 logo 仍在包内 | 门控缺失 | `app/assets/agent_logos/`、`app/assets/integration_app_logos/`、`app/assets/competitor-logos/`（`app/pubspec.yaml` assets 段）、`app/assets/images/omi-glass.png`、`limitless.png`、`omi-devkit-without-rope.png` | 已删除功能的资产残留 |
| D3 | 常驻服务偏多 | 部分 | BLE 设备服务无条件启动 `app/lib/services/services.dart:66-69`；手机麦泵常驻 `app/lib/services/phone_mic/phone_batch_mic_pump.dart:122,150-170`；挂件环存对账 `app/lib/services/wals/pendant_ring_custody.dart`；4 种 FGS 类型 `app/android/app/src/main/AndroidManifest.xml:98-121,217-250` | 内存/耗电 |
| D4 | 响应时间无基线 | 待验证 | 工具链存在（`app/tool/perf_gate.sh`、`app/tool/perf_device_run.sh`、`app/integration_test/perf/`）但本次未跑基准 | **无数据不下结论**，建议先建基线 |

> **符合项**：系统 TTS 为默认主路（`provider_settings.dart:208`）、系统 ASR 为默认 STT 主路（`provider_settings.dart:205`）、无障碍复用系统 AccessibilityService、通知复用系统通道。

### a.5 集成 / 连接智能体面（重点扫描）

这是泄漏面最大的一块。**隐藏菜单行 ≠ 移除功能**，且**启动时仍会发请求**。

| 表面 | file:line | 分类 | 二进制内逻辑 |
|---|---|---|---|
| 设置抽屉「集成」行 | `app/lib/pages/settings/settings_drawer.dart:188-194` | 门控依赖构建 define | 在 |
| 设置抽屉「连接智能体」行 | `app/lib/pages/settings/settings_drawer.dart:196-202` | 门控依赖构建 define | 在 |
| **对话详情「询问这段对话」→ ChatGPT** | `app/lib/pages/conversation_detail/page.dart:1318-1329`（`showAskAgentSheet`） | **门控缺失** | 在（弹层 `app/lib/pages/conversation_detail/widgets/ask_agent_sheet.dart` 零 localFork） |
| 对话详情「链接事件」行 | `app/lib/pages/conversation_detail/page.dart:1297-1305`（可见） | **门控缺失**（处理器守卫在 `:995` → 可见但静默无效） | 在 |
| **开发者设置 → MCP 段 / Developer API 段** | `app/lib/pages/settings/developer.dart:413,415` → `developer_mcp_section.dart`、`widgets/developer_api_keys_section.dart:30` | **门控缺失** | 在 |
| 开发者页打开即拉 MCP 密钥 | `app/lib/pages/settings/developer.dart:58` | **门控缺失** | 在 |
| 设置搜索「MCP」「Developer API」条目 | `app/lib/pages/settings/settings_search_index.dart:318-329`（destination=`developer`，**不在隐藏集**） | **门控缺失** | 在 |
| 设置搜索「连接智能体」条目（别名含 `mcp`/`claudeCode`） | `app/lib/pages/settings/settings_search_index.dart:260-266` | 门控依赖构建 define | 在 |
| 「开发者设置」抽屉行 | `app/lib/pages/settings/settings_drawer.dart:257-262` | **门控缺失** | 在 |
| Home「导出到集成」圆形按钮 | `app/lib/pages/home/page.dart:1275-1288` | 门控依赖构建 define | 在 |
| Home「接入你已在用的 AI」提示 | `app/lib/pages/home/page.dart:782-785` | 门控依赖构建 define | 在 |
| Home 前台恢复时 Apple Reminders 同步 | `app/lib/pages/home/page.dart:456-471` | **门控缺失** | 在 |
| 任务页溢出菜单「任务集成」 | `app/lib/pages/action_items/action_items_page.dart:254-259` | 门控依赖构建 define | 在 |
| 任务选择条「导出」按钮 | `app/lib/pages/action_items/widgets/task_selection_action_bar.dart:101-107` | 门控依赖构建 define | 在 |
| Chat 页「启用应用」→ CapabilityAppsPage | `app/lib/pages/chat/page.dart:325-330,1057-1074` | **门控缺失** | 在 |
| Deep link OAuth 回调分派（todoist/asana/google-tasks/clickup/google_calendar） | `app/lib/core/app_shell.dart:57-72,168-235,241-261,292-384` | **门控缺失** | 在 |
| 集成服务目录（14 个文件） | `app/lib/services/integrations/` | **门控缺失**（零 localFork 守卫） | 在 |
| 智能体服务目录（4 个文件） | `app/lib/services/agent_connect/` | **门控缺失** | 在 |
| 集成/任务集成/MCP Provider 注册 | `app/lib/main.dart:644,703-707,721-723,725` | **门控缺失** | 在 |
| **启动时拉集成状态** | `app/lib/core/app_shell.dart:448`（`TaskIntegrationProvider().loadFromBackend()`）、`:451`（`IntegrationProvider().loadFromBackend()`）、`:445`（`AppProvider().setAppsFromCache()`） | **门控缺失** | **冷启动即发请求** |
| 集成 API 端点 | `app/lib/backend/http/api/integrations.dart:31,53,72,91,113`、`task_integrations.dart:31,55,74,93,112,144,164,184,204,224,244`、`mcp_api.dart:10,21,36,52,71,76,86,94` | — | 在 |

> 内嵌后端 `tools/flutter_backend/` **不含**任何 integration / task-integration / mcp / agent 路由（grep 无命中）→ 冷启动这些请求在小蜗本地版里是**打向本地回环的 404**，但在**任何非内嵌构建**里会打向真实云端。
>
> 附带：`app/test/fork_lane_exclude.txt:10-12,18+` 把 `test/unit/settings_connect_agent_test.dart`、`test/widgets/task_delivery_test.dart`、`test/widgets/task_export_destination_test.dart` 列为 fork lane 排除项——**该清单本身就是「门控=隐藏」的书面证据**。

### a.6 云依赖残留小结

| 项 | 状态 | 证据 |
|---|---|---|
| Firebase / PostHog / Intercom / Crashlytics SDK | **已彻底移除** | `app/pubspec.yaml:12-150` 无相关依赖；PostHog → 本地适配器 `app/lib/utils/analytics/adapters/posthog_adapter.dart:12-17,92-108`；崩溃 → 本地日志 `app/lib/utils/debugging/crashlytics_manager.dart:11-16`；Intercom 空实现 `app/lib/utils/analytics/intercom.dart:1-24` |
| Firebase 配置语义 | 残留 | `app/lib/env/env.dart:10-18,139,167-175`、`app/lib/env/environment_profile.dart` |
| feature flag 拉取 | 依赖 define | `app/lib/backend/http/api/flags.dart:14`（`GET {base}v1/flags?surface=mobile`）→ 内嵌 = loopback |
| 公网探针 | 违背 | `app/lib/services/connectivity_service.dart:190-197` |
| 上游官网/商城链接 | 部分残留 | `app/lib/pages/shop/omi_shop.dart:20-21`（`www.omi.me/products/omi`），可达入口 `app/lib/pages/capture/connect.dart:33`、`app/lib/pages/onboarding/complete_screen.dart:114`、`app/lib/pages/settings/device_settings.dart:353` |
| 端侧模型下载（hf-mirror / k2-fsa） | 仅下载、不外发 | `app/lib/local_backend/on_device_models.dart:37-39`、`app/lib/services/on_device/on_device_model.dart:189` |

### a.7 硬件依赖残留小结（仍强制要设备的功能）

| 功能 | file:line |
|---|---|
| 后台连续录音（BackgroundMode） | `app/lib/services/capture/capture_controller.dart:2995` |
| 手机端实时会话采集 | `app/lib/services/capture/capture_composition.dart:90-97`（已废弃） |
| 实时预览 / live words | `app/lib/services/capture/capture_composition.dart:245-264`（`provider.addDeviceAudioListener(onPendant)`） |
| 挂件环存 / SD 音频下载与对账 | `app/lib/services/wals/pendant_ring_custody.dart`、`pendant_playback_copy.dart:27`、`flash_page_wal_sync.dart:157` |
| 设备健康 / 固件遥测 | `app/lib/utils/analytics/device_health_telemetry.dart:570,583`、`firmware_update_telemetry.dart:11,28,45` |
| 固件 OTA 依赖 | `app/pubspec.yaml:81-82`（nordic_dfu / mcumgr_flutter） |
| 配对 / 查找设备引导 | `app/lib/pages/onboarding/find_device/page.dart`、`app/lib/pages/apps/add_mcp_server_page.dart:191` |

> 与 invariant **INV-CAP-1**（`product/invariants/pendant-audio-retention.md`，locked：「用户未主动暂停麦克风前，吊坠采到的每一帧音频都被送达/持久化/留存于环形缓冲」）存在**定位冲突**——该 invariant 锁定的是吊坠音频留存，与「无硬件」定位相抵。**需机主定性**（保留 invariant 并把吊坠当可选配件，还是改写 invariant）。

### a.8 「门控缺失」与「构建未生效」分类汇总

| 分类 | 数量级 | 代表 | 处置 |
|---|---|---|---|
| **门控缺失**（小蜗构建里直接可见） | 约 20 处 | 创作者收款 Stripe/PayPal（B1）、对话详情「询问这段对话」「链接事件」、开发者页 MCP/Developer API、启动时集成 Provider 拉取、启动时订阅拉取、公网探针、BLE 服务无条件启动 | **立即修**，与构建无关，独立 PR |
| **门控依赖构建 define**（漏传即全失效） | 44 处 `localFork` 引用，覆盖付费/集成/账号/手机麦/唤醒/本地引导全部门控 | `settings_drawer.dart:128`、`settings_search_index.dart:57-66`、`usage_provider.dart:62-66`、`capture_composition.dart:400`、`settings_groups.dart:238,248` | **M14 收口构建身份**后，风险从「随时失效」降为「仅在故意错配时失效」 |
| **门控与构建无关** | 少量 | `app/lib/services/experiments/chat_apps_gate.dart:88-97`（恒 off）、`plan_storefront_gate.dart:4-7`、`on_device_overflow_gate.dart:4-7`（恒 false） | 已稳定，无需处理 |
---

## b. 构建身份分析

### b.1 define / flavor 清单

**出货身份类 define（`app/lib/`，共 43 个）** —— 关键 9 个：

| define | 类型/默认 | 读取位置 | 控制什么 |
|---|---|---|---|
| `OMI_LOCAL_FORK` | bool / **false** | `app/lib/env/local_fork.dart:5` | 小蜗总闸（账号/付费/集成/手机麦开关/本地身份） |
| `OMI_APP_PROFILE` | String / 按 flavor 回落 | `app/lib/env/environment_profile.dart:57,77` | 选 4 个 profile 之一 |
| `OMI_API_BASE_URL` | String / '' | `app/lib/env/env.dart:9` | 后端基址 |
| `OMI_EMBEDDED_BACKEND` | bool / **false** | `app/lib/local_backend/embedded_backend.dart:21` | 进程内后端 |
| `OMI_GIT_SHA` / `OMI_GIT_DIRTY` / `OMI_BUILD_NUMBER` | String | `app/lib/utils/build_provenance.dart:17-19` | **仅遥测**（App 内零 UI 消费者） |
| `OMI_PHYSICAL_QUALIFICATION` / `OMI_PHYSICAL_FIXTURE_UID` | bool / String | `app/lib/env/physical_qualification.dart:14-15` | 真机 capture-only 隔离通道 |
| `OMI_RAYBAN_DAT` | bool / false | `app/lib/utils/firmware_update_build_policy.dart:12` | 固件 OTA 策略 |
| `OMI_MOBILE_REFERRAL_CAMPAIGN` | bool / **true** | `app/lib/backend/http/api/referrals.dart:11` | 推荐返利活动 |

全仓 `fromEnvironment` 唯一名 **111 个**；其余 **68 个**全在 `app/test/**`、`app/integration_test/**`（`PERF_*`、`*_RENDER_OUTPUT`、`*_EVIDENCE_DIR`、`HOME_*` 等），**不入出货二进制**。desktop/ 与 web/ **不使用 dart-define**。

**Flavor**：Dart 侧只有 `Environment { prod, dev }`（`app/lib/flavors.dart:6-8`），未知 flavor 回落 dev（`:19-25`）而 `configureForStartup()` 直接抛错（`:33-36`）。Android `productFlavors`：`prod`（applicationId `icu.xiaowozhushou.app`，app_name「小蜗助手」）与 `dev`（`com.friend.ios.dev`，「小蜗 Dev」）——`app/android/app/build.gradle:90-103`。iOS 另有第三个 flavor `raybanDat`（`app/ios/Runner.xcodeproj/project.pbxproj:287,351,383`，Android 无）。

**env 文件**：dev 用 `.dev.env`（`app/lib/env/dev_env.dart:7`），prod 用 `.env`（`prod_env.dart:7`），二者键集相同（`:12-45`：`POSTHOG_API_KEY`、`API_BASE_URL`、`INTERCOM_*`、`GOOGLE_CLIENT_*`、`USE_WEB_AUTH`、`USE_AUTH_CUSTOM_TOKEN`）。**不入库**（根 `.gitignore:1-2` 的 `*.env` / `.env*`），仅有模板 `app/.env.template`。`setup_app_env` **不是脚本**，是 `app/setup.sh:196-240` 里的 bash 函数。

### b.2 profile 定义与后果

`app/lib/env/environment_profile.dart:6-38` 的四个 profile：

| profile | 默认基址 | 备注 |
|---|---|---|
| `local_dev` | `http://127.0.0.1:8000/` | dev flavor 默认 |
| `local_prod` | `http://127.0.0.1:8000/` | 仅 debug |
| `mobile_beta` | `https://api.omiapi.com/` | prod flavor 默认 |
| `production` | `https://api.omi.me/` | 显式指定 |

启动期已有两条断言（**都不覆盖 local-fork 维度**）：

- `Env.validateProfilePairing()` — `app/lib/env/env.dart:156-165`，调用 `app/lib/main.dart:172`：**非 prod flavor 必须 localDev；prod flavor 不能 localDev**。
- `Env.validateStartupRouting()` — `app/lib/env/env.dart:178-212`，经 `app/lib/startup_routing.dart`，调用 `app/lib/main.dart:174`：localDev 要求回环/私网端点；mobile_beta/production 要求 API **严格等于** `https://api.omiapi.com/` / `https://api.omi.me/`。

**没有任何断言**检查 `OMI_LOCAL_FORK`，也没有断言 `OMI_EMBEDDED_BACKEND` 与 `localFork` 的一致性。

### b.3 校验脚本覆盖

`app/scripts/validate_mobile_build_config.sh` 当前覆盖：

| 行 | 检查 |
|---|---|
| `:37-42` | dev→local_dev/`.dev.env`；prod→mobile_beta/`.env` |
| `:50-52` | profile 与 flavor 不匹配 → 拒绝 |
| `:55-57` | env 文件缺失 → 拒绝 |
| `:66-70` | 要求 `USE_WEB_AUTH=true` 且 `USE_AUTH_CUSTOM_TOKEN=true` |

**不校验**：`OMI_LOCAL_FORK`、`OMI_EMBEDDED_BACKEND`、`OMI_API_BASE_URL`、provenance 三件套，也**不校验 define 集合整体**。
另：`:57` 的报错文案「run `setup_app_env` ...」指的是 `app/setup.sh` 里的**函数**，不是可执行文件——文案误导。

### b.4 构建入口全枚举（哪些带 `OMI_LOCAL_FORK`）

| # | 入口 | flavor/profile | 带 `OMI_LOCAL_FORK`？ |
|---|---|---|---|
| 1 | `app/setup.sh:309-345` `run_build_android` | dev/local_dev | 否 |
| 2 | `app/setup.sh:544-604` `run_build_ios` | dev/prod | 否 |
| 3 | `app/setup.sh:605-650` CLI | — | 否 |
| 4 | `app/setup/scripts/setup.ps1:131-143` | dev/prod | 否 |
| 5 | `app/scripts/profile_flutter_android.sh:137-143` | dev/local_dev | 否 |
| 6 | `app/scripts/rayban_dat.sh:399-410` | raybanDat | 否（固件专用） |
| 7 | `app/tool/perf_sim_profile.sh:90-125` / `perf_device.py:92-93` / `perf_harness.sh:8` / `perf_gate_runner.py:45` | dev/local_dev | 否 |
| 8 | **`.github/workflows/mobile-app-checks.yml:709`** | dev/local_dev | 否 **只带 `OMI_APP_PROFILE=local_dev` 一项** |
| 9 | `.github/workflows/mobile-app-checks.yml:493,592,895` | dev | 否（无 define） |
| 10 | **`codemagic.yaml:139-146,365-372,529-536,936-943`** | prod/production | 否（无 `OMI_APP_PROFILE`） |
| 11 | **`app/README.md:119-125`**（文档教的手工构建） | dev/local_dev | 否 **文档教出来的包是坏的** |
| 12 | `app/.vscode/launch.json:10-13` | dev/local_dev | **是** —— 但不是命令行出包路径 |
| 13 | 仓库外 `~/xw-test-refresh/evidence/real-device-b15/scripts/build.sh:20-27` | dev/local_dev | **是** —— 唯一已知良品配方，但在仓库外 |
| 14 | `app/tool/test_fork_lane.sh:88-93` | flutter test | **是** —— 但只出测试，不出包 |

> **统计：能产出 APK/IPA 的入口 14 个，只有 2 个带 define，其中 1 个不是命令行出包路径；仓库内没有任何一条命令能复现已知良品配方。**
>
> **在途修正**：M14 分支 `fix/m14-onboarding-cleanup` 已新增 `app/scripts/local_dev_dart_defines.sh` 作为 canonical define 真源（`OMI_APP_PROFILE=local_dev` + `OMI_LOCAL_FORK=true`；**故意不含** `OMI_EMBEDDED_BACKEND`，注释说明内嵌后端是「可选的独立 define」），并扩展 `app/scripts/validate_mobile_build_config.sh`：新增 `--dart-define KEY=VALUE` 与 `OMI_DART_DEFINES` 解析，dev 构建缺 `OMI_LOCAL_FORK` 即 exit 1、prod 构建带 `OMI_LOCAL_FORK=true` 即 exit 1。**这已覆盖本节问题的一半**，但 CI `:709`、codemagic 4 处、`app/README.md:119-125` 三个入口仍不经过该校验器。
>
> Provenance 两个脚本都不负责「小蜗身份」：`app/scripts/build_provenance_dart_defines.sh:105-109` 只输出 git 三件套；`app/scripts/mobile_release_identity.py:135-160` 只解析发布标签。`OMI_LOCAL_FORK`/`OMI_EMBEDDED_BACKEND`/`OMI_APP_PROFILE` 全在 provenance/release 体系之外，属于「运行时构建脚本 + 手工 --dart-define」的灰色地带——**这正是缺陷的根因**。

### b.5 组合矩阵：哪些组合产生「不同的应用」

| # | flavor | profile | 关键 define | 实际行为 | 危险度 |
|---|---|---|---|---|---|
| A | dev | local_dev（默认） | 无 | `localFork=false` → 付费/账号/集成面**可见**，手机麦开关**隐藏**，走上游登录；无进程内后端 | 最高 |
| B | dev | local_dev | `OMI_APP_PROFILE=local_dev`（CI `:709`） | 与 A **完全等价**（profile 本就默认 local_dev） | **已发货** |
| C | dev | local_dev | `OMI_LOCAL_FORK=true`，无 `OMI_EMBEDDED_BACKEND` | 门对但功能空：指向 loopback 却无服务 | 中 |
| D | dev | local_dev | `OMI_LOCAL_FORK=true` + `OMI_EMBEDDED_BACKEND=true` + `OMI_API_BASE_URL=http://127.0.0.1:8100/` + provenance | **唯一真正的小蜗本地版** | 正确 |
| E | dev | local_dev | `OMI_EMBEDDED_BACKEND=true`，**无** `OMI_LOCAL_FORK` | 进程内后端在跑，但 UI 门全开、手机麦隐藏、走上游登录 | **最隐蔽的混合体** |
| F | dev | production/mobile_beta | `OMI_APP_PROFILE=production` | `validateProfilePairing` 抛错 → 启动即失败 | fail-closed |
| G | prod | production（默认） | provenance（codemagic 4 处） | 完整上游 App，但**小蜗品牌**（`build.gradle:94`「小蜗助手」、`flavors.dart:40`「小蜗」），后端 `https://api.omi.me/` | **品牌与数据平面错配** |
| H | prod | production | + `OMI_LOCAL_FORK=true` | 账号面被隐藏却连生产 API | 理论最危险，当前无入口触发 |

> **A / B / E** 是「看起来像小蜗但门全关」的组合，其中 **B 已由 CI `mobile-app-checks.yml:709` 实际生产出来**（B16/B17 装机即 B 类）。
> **G** 是「小蜗品牌打上游平面」——prod flavor 的 applicationId 已是 `icu.xiaowozhushou.app`，但 codemagic 不带 `OMI_APP_PROFILE` → profile 默认 `production` → 基址 `https://api.omi.me/`。**需机主决策是否继续发布。**

### b.6 App 内构建身份

- **不显示**：`OMI_GIT_SHA`/`OMI_GIT_DIRTY`/`OMI_BUILD_NUMBER` 的唯一消费者是遥测（`app/lib/utils/analytics/analytics_manager.dart:323-325`、`app/lib/utils/debugging/crashlytics_manager.dart:34-36`）。关于页只显示平台包版本号（`app/lib/pages/settings/settings_groups.dart:461-478`），**与 `OMI_BUILD_NUMBER` 是两套数字**，且不含 flavor/profile/local-fork/git sha。
- **无断言**：见 b.2。
### b.7 唯一核心构建身份方案（**只提案，不实施**）

**推荐 = 方案 A + 方案 C1/C2/C3/C4，暂不做方案 B。**

> **与 M14 的重叠（必须去重，避免两条线做同一件事）**：M14 分支已实现 **C1 的主体**（校验器接受并强制 `--dart-define` 集合）与 **A 的一半**（canonical define 脚本 `app/scripts/local_dev_dart_defines.sh`）。因此本方案对 M14 的**增量**只剩四项：
> 1. **单一出包入口脚本**（把 canonical define 喂给所有构建路径，而不只是 `app/setup.sh`）；
> 2. **About 页显示构建身份**（M14 未做）；
> 3. **启动期身份断言**（M14 只在构建期校验，启动期无断言）；
> 4. **CI / codemagic 改为「调用校验器」而不是「各自维护 define 列表」**（M14 未动这两个文件）。

#### 方案 A：fork-local 单一入口 `scripts/build-xiaowo.sh`
- 职责：① 计算 canonical define 集；② 调校验脚本；③ 调 `flutter build apk/ios`。
- 触碰上游文件：**0**（根 `scripts/` 是 fork 主导目录）。
- 缺陷：**不能阻止别人用旧路径构建**——只是「又一条正确路径」。

#### 方案 B：新增 `xiaowo` flavor —— **不推荐**
- 需改：`app/android/app/build.gradle:90-103`、`app/ios/Runner.xcodeproj/project.pbxproj`、`app/flavorizr.yaml`、`app/lib/flavors.dart:6-16`、`app/lib/env/environment_profile.dart`。
- 冲突风险**最高**（pbxproj churn 9、build.gradle churn 11、flavors.dart 上游占 3/4 提交）。
- **理由**：flavor 表达不了 `OMI_LOCAL_FORK`（仍需 define），等于把「flavor 维度」与「define 维度」再叠一层，**多一个可错配维度**；而已发货缺陷恰恰是 define 维度的问题。

#### 方案 C1：严格校验脚本（新增 `scripts/validate-xiaowo-build-identity.sh`）
- 拒绝：缺 `OMI_LOCAL_FORK`、缺 `OMI_EMBEDDED_BACKEND`、flavor↔profile↔define 不一致、`OMI_API_BASE_URL` 与 profile 冲突、provenance 三件套缺失。
- 触碰上游文件：**0**。

#### 方案 C2：单一出包入口（= 方案 A），内部先跑 C1 再构建
- 触碰上游文件：**0**。

#### 方案 C3：About 页显示构建身份
- 落点：`app/lib/pages/settings/settings_groups.dart:434-489`（该文件 fork 主导，churn 11，其中 9 次为 HXhlx）+ 数据源 `app/lib/utils/build_provenance.dart`（已存在，**当前 App 内零 UI 消费者**，加 UI 消费不新增读取点）。
- 触碰上游文件：1（**追加式** ~10 行）。冲突风险**低-中**。

#### 方案 C4：启动期断言「local-fork 身份自洽」
- 断言函数放 **fork 自有新文件**（如 `app/lib/env/xiaowo_build_identity.dart`），**不在** `app/lib/env/env.dart` 改（该文件 fork 已 4 次改、冲突面大）。
- 调用点只加 **1 行**到 `app/lib/main.dart:172-174` 已有的 try 块内。
- 冲突风险**中-高**（`main.dart` churn 29，最热），但只加 1 行 → 实际冲突面很小。**建议最后做、单独 PR。**

#### 迁移成本与上游合并影响

| 文件 | 近 200 提交 churn | 归属 | 冲突风险 | 方案中的处置 |
|---|---|---|---|---|
| `app/scripts/validate_mobile_build_config.sh` | 1（Nik 100%） | **纯上游** | 低-中 | **不改**；新增 fork 自有校验脚本 |
| `app/lib/env/` | 6（HXhlx×4） | 混合 | **高** | 只**新增文件**，不改既有 |
| `codemagic.yaml` | 5（140 KB） | 混合 | **高** | **本轮不触碰**；CI 改调校验脚本而不是塞 define 列表 |
| `.github/workflows/mobile-app-checks.yml` | **10（最热）** | 混合 | **最高** | **本轮不触碰**（同上） |
| `app/lib/main.dart` | **29** | 上游高频 | **最高** | 只加 1 行调用 |
| `app/lib/pages/settings/settings_groups.dart` | 11（HXhlx×9） | fork 主导 | 低-中 | 追加式 About 身份块 |
| 根 `scripts/` | ≥200（fork 主导） | fork 主导 | 无 | 新增 `build-xiaowo.sh`、`validate-xiaowo-build-identity.sh` |

#### 保持 merge-friendly 的硬约束

1. 新增文件只放 fork 主导目录（根 `scripts/` 或 `app/scripts/`），**不与上游同名** → 永不冲突。
2. 对上游既有文件只做**追加**，不改既有行、不重排、不格式化。
3. **不碰** `codemagic.yaml` 与 `.github/workflows/mobile-app-checks.yml`：让它们**调用**校验脚本，而不是往里塞 define 列表（那会让每次上游同步都冲突）。
4. 不动 `app/flavorizr.yaml` / `pbxproj` / `build.gradle`（生成物 + 高 churn）。

#### 需机主决策的 7 点

1. **canonical 集合到底含哪些 define**？建议最小集 = `OMI_LOCAL_FORK=true` + `OMI_EMBEDDED_BACKEND=true` + `OMI_APP_PROFILE=local_dev` + `OMI_API_BASE_URL`（127.0.0.1:8100）+ `OMI_FIREBASE_AUTH_EMULATOR_HOST` + provenance 三件套；`OMI_DEV_CONTROLS` 是否进正式包需定。
2. **API 基址用 8100 还是 8000**？四者不一致：`environment_profile.dart:12` = 8000、`launch.json:13` = 8100、`app/setup.sh:55` = 8000、`app/setup.sh:57` = `10.0.2.2:8000`。**需定一个。**
3. **`.dev.env`/`.env` 算 canonical 的一部分吗**？现在 `API_BASE_URL` 既可来自 env 文件也可来自 define（`env.dart:9` define 优先）→ 需定谁是权威。
4. **codemagic 的 4 个 prod 包要不要继续发**？现状是「小蜗品牌 + 上游数据平面」（组合 G）。要么停发，要么明确它是「上游兼容包」并做品牌隔离。
5. **两套 build number 怎么办**？`build_provenance.dart:18` 的 `OMI_BUILD_NUMBER` vs About 页的 PackageInfo buildNumber。
6. **身份不符时给用户可见提示，还是启动硬失败**？
7. **`Makefile` 的 `origin/main` → `xiaowo-main` 修正归谁**？`Makefile:47-48` 与 `scripts/setup-refresh-main.sh:7-8` 两处（属 M14 还是独立 PR）。

---

## c. 与 M14 / M15 的边界

### c.1 M14 实际范围（**已核实**：分支 `fix/m14-onboarding-cleanup`，2 个提交，24 文件，+692/-499）

| 分支上的改动 | 内容 | 覆盖本报告的发现 |
|---|---|---|
| `f8bd091a3c5` fix(onboarding): clean up the first-run flow of the account-free build | **删除** `app/lib/pages/onboarding/local/local_fork_onboarding_flow.dart`（143 行）与 `local_fork_onboarding_flow_test.dart`；`app/lib/mobile/mobile_app.dart` 改用 `opensOnboardingWrapper(localFork: localFork)` 统一路由；重排 `pocket_onboarding_flow.dart` / `pocket_pairing_step.dart` / `pocket_wake_step.dart` / `wrapper.dart` / `found_devices.dart`；新增 `local_fork_onboarding_gates_test.dart`、`pocket_onboarding_pairing_page_test.dart` | REQ-ONB-01/02/08 —— **SPEC-1130 §4.1 的三步引导已被取代** |
| `ee393fb0fec` fix(settings): keep the local-only recording rows behind one testable rule | 把 `env.localFork && PlatformService.isAndroid` 从 `settings_groups.dart` 抽到 `local_fork.dart` 的单一可测规则，并覆盖四个分支 | REQ-P1-07、REQ-P1-08、REQ-P1-11 |
| 同分支的构建部分 | 新增 `app/scripts/local_dev_dart_defines.sh`（canonical：`OMI_APP_PROFILE=local_dev` + `OMI_LOCAL_FORK=true`；**故意不含** `OMI_EMBEDDED_BACKEND`）；`validate_mobile_build_config.sh` +85（新增 `--dart-define` 与 `OMI_DART_DEFINES` 解析；dev 缺 `OMI_LOCAL_FORK` → exit 1；prod 带 `OMI_LOCAL_FORK=true` → exit 1）+ 测试 +42；`app/setup.sh` +47；`mobile_build_wrapper_test.sh` 同步 | REQ-CI-01（部分）、REQ-CI-02（部分）、REQ-P1-10（部分） |

**M14 尚未覆盖**（仍在 M14 范围内或需新任务）：About 页构建身份（REQ-CI-03）、启动期身份断言（REQ-CI-04）、CI `:709` 补 define（REQ-CI-05）、codemagic prod 包定性（REQ-CI-08）、单一出包入口脚本（REQ-CI-01 的一半）。

**另**：REQ-CI-06（`origin/main` 不存在导致 `make preflight` / `make setup` 不可用）**已被开放 PR #56 `fix/base-ref-defaults-fork` 覆盖**（改 `Makefile`、`scripts/setup-refresh-main.sh`、`scripts/pr_preflight_all.py`、`scripts/pre-push`），该 PR 尚未合并。

### c.2 M15 实际范围（分支 `HXhlx/m15-wake-owner-gate`：**与 origin/xiaowo-main 同点、零提交，尚未开工**）

| 发现 | 对应需求 | M15 需要做什么 |
|---|---|---|
| `WakeWordListener` 服务不存在（spec §4.3 要求） | REQ-P1-05 / REQ-MW-04 | 新建常驻监听；SPEC-1130 §4.3 已给出 suspend/resume 协调点（`capture_controller.dart` 的 2 个 start/stop 路径） |
| `SherpaKws` 无生产调用方 | REQ-P1-05 | surface 已就绪，直接接线 |
| `kwsEnabled` 只落盘无消费者 | REQ-P1-05 | `app/lib/backend/preferences.dart:982-983` |
| 唤醒词设置（预设 + 自定义 tokens）已有 | REQ-P3-04 | `app/lib/local_backend/wake_word.dart:3-13`、`app/lib/pages/settings/wake_word_editor.dart:10` |
| 主人声纹：向量持久化 / 删除 / 标志位已就绪 | REQ-MW-05 / REQ-SEC-08 | `app/lib/local_backend/owner_voiceprint.dart`、`app/lib/pages/settings/owner_voiceprint_page.dart:36`、`preferences.dart:985-986`；**M14 分支保留了 `owner_voiceprint_step.dart`**，声纹入口未被取消 |
| 声纹作为唤醒前置条件（无声纹不开唤醒） | REQ-MW-05 | M15 主体 |
| 口径澄清（已解） | REQ-ONB-08 | M14 把配对说明改为纯文字（`pocket_wake_step.dart` 的 `PocketWakeInstructions` 注释：「**Text only. The onboarding carries no photos**」），**与 M15 不冲突**；「纯文字引导」的机主原话仍建议一句确认 |

### c.3 需新任务（建议拆分与优先级）

| 建议编号 | 任务 | 优先级 | 覆盖需求 | 理由 / 边界 |
|---|---|---|---|---|
| **M17** | **移除付费与创作者收款面（真删，不是隐藏）** | **P0** | P2-01..P2-07、P2-09、P4-08 | 含唯一的「门控缺失」付费面（创作者收款 Stripe/PayPal）；同时删计费端点客户端、档位/价格模型、付费 l10n、启动时订阅拉取；并新增 invariant「小蜗移动端不售出任何套餐」 |
| **M18** | **本地化硬闸：数据默认不出设备 + 端侧模型为默认路径** | **P0** | P1-01..P1-04、P1-13、P3-02、P3-05、P3-09 | 把「不出设备」从用户路由改成构建身份硬闸；把默认 LLM 链改为端侧优先；关掉公网探针 |
| **M19** | **移除集成与连接智能体面（含启动期请求）** | **P1** | SEC-03、SEC-05、SEC-06、P4-05、P4-08 | 删页面 + 删 Provider 注册 + 删启动期 `loadFromBackend()` + 删 OAuth deep link 分派 + 删 MCP/Developer API 段 |
| **M20** | **解除硬件强依赖（BLE 服务、BackgroundMode、环存对账）** | **P1** | P1-05、P1-07、P1-09、P1-11、P4-06 | 与 M15 有交叉（手机麦是替代采集源）；需与机主确认 pendant 定位（见 INV-CAP-1 冲突） |
| **M21** | **端侧模型治理：落地已批准的 LLM 换代 spec + 模型管理（删除/余量/续传）** | **P1** | P3-03、P3-06、P3-07、P3-08、CI-07 | spec 已批准但零实现；这是「提供本地模型」支柱最实的一块；工作量最大，建议独立 PR 串行 |
| **M22** | **上游商城与残留链接清理** | **P2** | SEC-04、ONB-05 | `app/lib/pages/shop/omi_shop.dart:20-21` 等 |
| **M23** | **响应时间与内存基线** | **P2** | P4-06、P4-09 | 先建基线再优化；仓库已有 perf 工具链 |
| **M24** | **过期产品实验文档归档** | **P3** | P2-09 | 防止后续 agent 把陈旧文档当规范 |
| **M25** | **构建身份收尾（与 M14 分工）** | **P1** | CI-01（另一半）、CI-03、CI-04、CI-05、CI-08 | 只做 M14 没做的四项：单一出包入口、About 身份、启动期断言、CI/codemagic 改调校验器。**必须与 M14 分支去重后再开工** |

---

## d. 待验证清单（本报告不下结论的点）

| # | 事项 | 原因 / 需要什么 |
|---|---|---|
| 1 | 系统 ASR（`local-asr-system`）是否真离线 | `SystemAsrPlugin.kt:150` 只设 `EXTRA_PREFER_OFFLINE=true`，未用 API31+ `createOnDeviceSpeechRecognizer`；MIUI/小爱引擎是否外传需真机抓包 |
| 2 | B16/B17 装机是否确实缺 `OMI_LOCAL_FORK=true` | 本报告用「引导流程形态」做了强反证（Pocket vs LocalFork），但**未直接反编译 APK 的 kernel 快照**；如需铁证可对 `~/xw-test-refresh/wt-m11/app/build/app/outputs/flutter-apk/app-dev-debug.apk` 提取 kernel_blob 判定 |
| 3 | 出厂 APK 的实际 define 组合 | 本仓无 upstream remote、也无「出厂构建脚本」；Codemagic 侧配置不在本仓可见范围 |
| 4 | 非内嵌构建下冷启动是否真的打出 `v1/integrations/*` | 依赖实际 API 基址；需抓包 |
| 5 | prod flavor 下公网探针的真实频率与是否真发出 | `connectivity_service.dart:190-197` 条件推断为「会走公网分支」，需实机抓包 |
| 6 | 响应时间 / 内存占用 | 本次未跑 perf 基准，**无数据不下结论** |
| 7 | Linear HX-143 / HX-144 原文 | 本机无 Linear 连接器；M14/M15 范围按交办说明与 `kit/RULES.md` 2026-12-16 裁定核对 |
| 8 | 后端是否仍提供 `v1/payments/*` 全套端点 | Python 后端不在本工作区 |
| 9 | 创作者收款行在真实小蜗构建中的可见性 | 静态链路已闭合（`developer.dart:405-406` → `settings_destinations.dart:139-140` → `PaymentsPage`），但未启动应用确认无额外运行时条件 |
| 10 | `app/lib/env/env.dart:167` 的 `validateFirebaseProject` 是否有生产调用点 | grep 仅命中 `app/test/unit/env_test.dart:85`，判定为死代码，但未做编译器 dead-code 分析 |

---

## e. 交办说明与实际不符的订正

| # | 交办说明原文 | 实际 |
|---|---|---|
| 1 | `settings_drawer.dart:137/162/205-215` | 实际门控在 **128**（外层块）、**145-148**、**152-155**、**188**、**196** |
| 2 | `settings_destinations.dart:57 open() 守卫` | 守卫在 **54** |
| 3 | 「试用横幅 `settings_destinations.dart:90-91`」 | 该文件**没有 trial banner**；**86-88** 是「`upgrade` → `UsagePage`」 |
| 4 | 「约 10 个 define」 | 出货身份类 define 在 `app/lib/` 共 **43 个**；全仓唯一名 **111 个** |
| 5 | 「B17 APK 缺 `OMI_LOCAL_FORK`」 | 成立，且本次获得独立佐证（见 0.3） |
| 6 | 「`xiaowo-main` 是上游分支」 | `xiaowo-main` 是**本 fork 自己的主线**；本仓无 upstream remote，`origin/main` 不存在 |
| 7 | 「M14 引导五项（HX-143）」 | 「五项」可与 `kit/RULES.md`「2026-12-16 机主裁定」的 5 条一一对应；**Linear HX-143 原文字句待验证** |
| 8 | 「M14 在修构建配置」 | ✅ 属实，但**范围更宽**：M14 分支 `fix/m14-onboarding-cleanup` 除构建身份外还**删除**了 `app/lib/pages/onboarding/local/local_fork_onboarding_flow.dart`（143 行）并重排 Pocket 引导 → SPEC-1130 §4.1 的三步引导已被取代 |
| 9 | 「M15 唤醒+主人声纹门禁（HX-144，机主已批准）」 | ✅ 属实；M15 分支 `HXhlx/m15-wake-owner-gate` **零提交**，尚未开工。声纹侧基础已就绪，缺唤醒链路 |
| 10 | 「历史泄漏逐个修过（c40940f7c8 task-integration leaks），无系统清剿记录」 | ✅ 属实；c40940f7c8 改的是 6 个文件的**入口门控**，集成服务目录、Provider 注册与启动期拉取**至今未清**；`app/test/fork_lane_exclude.txt` 已把相关测试列为排除项 |
| 11 | 「约 10 个 define + dev/prod flavor」 | 出货身份类 define 在 `app/lib/` 为 **43 个**，全仓 `fromEnvironment` 唯一名 **111 个**；flavor 为 prod/dev（Android）+ prod/dev/raybanDat（iOS） |

---

## f. 本次明确没有做的事

- 没有改任何生产代码、测试、CI、门禁或 l10n；本分支只新增两份文档。
- 没有构建 APK、没有跑 `flutter test`、没有跑 perf 基准、没有碰真机。
- 没有合并 PR、没有 push main、没有部署。
- 没有访问 Linear（本机无连接器），因此 HX-143 / HX-144 以交办说明 + `kit/RULES.md` 裁定为准。
- 没有删除或改写任何过期实验文档（列入 M24）。
