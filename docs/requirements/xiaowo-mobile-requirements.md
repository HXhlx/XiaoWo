# 小蜗移动端需求规格表

| 项 | 值 |
|---|---|
| 文档版本 | v1（M16 首版） |
| 审核日期 | 2026-12-17 |
| 审核基准 | `origin/xiaowo-main` `9424a720d87`（本 fork 主线；HEAD 与 origin 双向 0 提交） |
| 仓库 | `HXhlx/XiaoWo`（fork，Flutter 应用在 `app/`） |
| 审核范围 | 移动端（`app/lib/`、`app/android/`、`app/ios/`、`tools/flutter_backend/`）的**定位合规性** |
| 本次不做 | 不改生产代码 / 测试 / CI / 门禁；不合并 PR；不 push main；不部署 |
| 配套报告 | [.agent-brief/m16-positioning-audit.md](../../.agent-brief/m16-positioning-audit.md) |

## 0. 阅读与状态口径

### 0.1 状态列口径（与 `desktop/context-for-claude/docs/requirements-checklist.md` 的编号+状态范式一致）

| 状态 | 含义 |
|---|---|
| **符合** | 代码中该行为已存在，且不依赖任何「构建时必须带对 define」的条件才成立 |
| **部分** | 机制存在但有缺口：默认路径不对、入口缺失、或只在部分条件/平台下成立 |
| **违背** | 与机主定位直接冲突：面向用户可见，或默认行为违反 |
| **未实现** | 应做而完全没做，代码中无对应物 |
| **待验证** | 本次无法用代码/证据判定，需实机或人工确认（**不猜**） |

### 0.2 「门控」口径（本表所有证据列的判读依据）

小蜗的所有定位门控都基于一个**编译期常量**：

- `app/lib/env/local_fork.dart:5` — `const bool localFork = bool.fromEnvironment('OMI_LOCAL_FORK');`（默认 `false`）
- `app/lib/providers/usage_provider.dart:62-66` — 付费面总闸 `showSubscriptionUiFor() => !localFork && (storefrontFlag ?? true)`
- `app/lib/pages/settings/settings_search_index.dart:57-66` — `localForkHiddenDestinations` 隐藏集合

因此「被隐藏」≠「被移除」，且**只要构建漏传 `OMI_LOCAL_FORK=true`，所有门控同时失效**。证据列按下列三类标注：

| 标注 | 含义 |
|---|---|
| **门控缺失** | 该表面没有任何隐藏逻辑，在小蜗构建里直接可见/可达 |
| **门控依赖构建 define** | 隐藏成立的前提是构建时烤入 `OMI_LOCAL_FORK=true`；漏传即完全暴露 |
| **门控与构建无关** | 真实运行时判断（服务端字段 / 常量 false / 平台判定），不随 define 变化 |

### 0.3 来源代号

| 代号 | 出处 |
|---|---|
| `OWN-1217` | 机主 2026-12-17 原话归纳的四条定位（见配套报告 a 节） |
| `OWN-1216` | 机主 2026-12-16 裁定（引导五项），记录于 `~/xw-test-refresh/kit/RULES.md`「2026-12-16 机主裁定」 |
| `PRODUCT` | `PRODUCT.md` |
| `INV-*` | `product/invariants/*.md` |
| `SPEC-1130` | `docs/superpowers/specs/2026-11-30-local-onboarding-three-pages-design.md` |
| `SPEC-1202` | `docs/superpowers/specs/2026-12-02-on-device-llm-engine-replacement-design.md` |
| `HX-143` | Linear：M14 引导五项（本机无 Linear 连接，条目内容按 `OWN-1216` 五条裁定核对，**Linear 原文字句待验证**） |
| `HX-144` | Linear：M15 唤醒 + 主人声纹门禁（机主已批准；**Linear 原文字句待验证**） |
| `GH-30` | GitHub issue `HXhlx/XiaoWo#30`「小蜗第一阶段测试刷新：阶段跟踪」 |
| `B16/B17` | 真机验证报告 `~/xw-test-refresh/runs/B16/report.md`、`B17/report.md`（阶段材料，不进本仓库） |

### 0.4 任务列代号

| 代号 | 含义 |
|---|---|
| `M14` | 构建配置修复（机主已在办） |
| `M15` | 唤醒 + 主人声纹门禁（HX-144，机主已批准） |
| `M16` | 本任务：定位审核 + 需求规格表（本文件） |
| `M17+` | **本审计新建议的任务**（编号为建议值，见配套报告 c 节） |

---

## A. 定位支柱一：纯本地、无硬件

| ID | 需求描述 | 来源 | 验收标准 | 当前状态 | 证据 file:line | 对应任务 |
|---|---|---|---|---|---|---|
| REQ-P1-01 | 对话、音频、转写数据默认不得离开设备 | OWN-1217 | 默认配置下不出网；用户可见的「数据留在设备」可验证 | **违背** | `app/lib/backend/preferences.dart:865`（`autoSyncOfflineRecordings` 默认 **true**）；`app/lib/providers/sync_provider.dart:572-575`（`autoUploadEnabled: !useCustomStt && autoSyncOfflineRecordings && …`）→ 默认 `useCustomStt=false` 时手机麦录音**走自动上传** | M17 |
| REQ-P1-02 | 「音频不出设备」需有与构建身份绑定的硬闸，而非依赖用户选择 STT 路由 | OWN-1217 | 小蜗构建下 `onDeviceOnly` 恒为真，与用户路由无关 | **违背** | `app/lib/services/wals/mobile_standard_batch.dart:222`（`phoneOnly: _keepsPhoneAudio()`）；`app/lib/services/capture/capture_composition.dart:343`（`keepsPhoneAudio: () => SharedPreferencesUtil().onDeviceSttSelected`）；`app/lib/backend/preferences.dart:849`；硬闸本身在 `app/lib/services/wals/local_wal_sync.dart:3632`（`if (wal.onDeviceOnly) return null;`） | M17 |
| REQ-P1-03 | 端侧 STT 为默认转写路径 | OWN-1217 | 默认 ASR 主路为端侧，且不外发 | **部分** | 默认主路是系统识别器：`tools/flutter_backend/lib/src/provider_settings.dart:205`（`local-asr-system`）；`app/lib/local_backend/system_asr_surface.dart:14-98`；但「离线」只是提示——`app/android/app/src/main/kotlin/com/friend/ios/a11y/SystemAsrPlugin.kt:150` 仅设 `EXTRA_PREFER_OFFLINE=true`，未用 API31+ `createOnDeviceSpeechRecognizer` | M17 / **待验证**（系统识别器是否真离线，需真机抓包） |
| REQ-P1-04 | 端侧 LLM 不得以云端 API 为前置 | OWN-1217 | 聊天默认可纯端侧完成 | **违背** | `tools/flutter_backend/lib/src/provider_settings.dart:203-212`（`llm: RouteChain(primary: '', fallbacks: ['modelscope','siliconflow','unisound','xfyun'])`）；注释 `:188-190`「端侧 LLM 保持 opt-in，云卡是默认聊天路径」；`local-llm` 需用户在卡片里手选才会下载 | M17 |
| REQ-P1-05 | 端侧 KWS（唤醒词）模型可用并接入录音链路 | OWN-1217 / SPEC-1130 §4.3 | 唤醒命中可触发前台聊天语音 | **未实现**（有模型无功能） | 模型与卡片齐备：`app/lib/local_backend/sherpa_kws_surface.dart:22-113`；`app/lib/local_backend/on_device_models.dart:131-143`（`local-kws`）；但 `SherpaKws` **无任何生产调用方**；开关 `app/lib/backend/preferences.dart:982-983`（`kwsEnabled`）只落盘无消费者；spec 要求的常驻监听服务 `app/lib/services/wake/wake_word_listener.dart` **不存在** | **M15** |
| REQ-P1-06 | 端侧说话人嵌入 / 说话人分离可用 | OWN-1217 | 说话人命名与分离在设备上完成 | **符合** | `app/lib/local_backend/sherpa_voiceprint_surface.dart:15-62`（CAM++ `SpeakerEmbeddingExtractor`）；`app/lib/local_backend/sherpa_diarization_surface.dart:17-74`；`app/lib/local_backend/owner_voiceprint.dart:81-166`；卡片 `local-diar` `tools/flutter_backend/lib/src/provider_catalog.dart:243-250` | — |
| REQ-P1-07 | 手机麦克风可独立持续收音（不依赖 pendant） | OWN-1217 | 仅手机即可连续录音并生成对话 | **部分** | `app/lib/services/phone_mic/phone_batch_mic_pump.dart:17-24,150`（**Android-only**，iOS 无原生模块，`app/ios/` 无任何 PhoneMic 文件）；装载受 define 门控：`app/lib/services/capture/capture_composition.dart:400`（`if (env.localFork) _installPhoneBatchMicPump(provider, lane);`）；默认关：`app/lib/backend/preferences.dart:1093` | M14（装载）+ M17 |
| REQ-P1-08 | 「手机麦克风录音」开关在小蜗构建中可见可达 | OWN-1217 | 设置 › 录音与转录 下可见可切换 | **违背**（当前装机不可见） | 行渲染条件 `app/lib/pages/settings/settings_groups.dart:238,248`（`if (env.localFork && PlatformService.isAndroid)`）= **门控依赖构建 define**；B16/B17 装机实测为**上游 Pocket 引导**（语言页→姓名→权限→供应商→配对），而非小蜗 3 步引导 → 该装机 `OMI_LOCAL_FORK` 未生效 | **M14** |
| REQ-P1-09 | 后台连续录音不得强制要求 pendant BLE 设备 | OWN-1217 | 无硬件时后台模式仍可用或明确不提供 | **违背** | `app/lib/services/capture/capture_controller.dart:2995`（`'[BackgroundMode] enable rejected — no device with native BLE route'`）；手机端实时采集已废弃：`app/lib/services/capture/capture_composition.dart:90-97`（`@Deprecated('Conversation capture uses wearable audio.')`） | M17 |
| REQ-P1-10 | 小蜗构建不得以任何形式依赖云端服务 | OWN-1217 | 无网络时全部功能可用 | **违背** | 两开关彼此独立，**无任何代码要求 `localFork ⇒ embedded`**：`app/lib/main.dart:256`（`if (kEmbeddedLocalBackend)`）与 `:302`（`if (localFork)`）；prod flavor 下基址为 `https://api.omi.me/`（`app/lib/env/env.dart:8`、`app/lib/env/environment_profile.dart:33`），应用会以 `local-dev-user` 身份向远程 API 发全部请求 M14 分支 `fix/m14-onboarding-cleanup` 的校验器会拒绝缺 `OMI_LOCAL_FORK` 的 dev 构建，但**仍不要求 `OMI_EMBEDDED_BACKEND`**，故该组合仍可达。 | **M14**（构建约束）+ M17 |
| REQ-P1-11 | 不得依赖 pendant / wearable 硬件完成核心采集 | OWN-1217 | 无配对硬件时应用可用 | **违背** | BLE 桥无条件注册：`app/lib/main.dart:330-342`；设备服务无条件启动：`app/lib/services/services.dart:66-69`；连接状态机 `app/lib/providers/device_provider.dart:74,1125,1166,1225,1274-1275,1424-1425`；固件依赖仍在 `app/pubspec.yaml:81-82` | M17 |
| REQ-P1-12 | 遥测/崩溃/客服不得外发 | OWN-1217 | 无分析 SDK 外发 | **符合** | PostHog → 本地适配器：`app/lib/utils/analytics/adapters/posthog_adapter.dart:12-17,92-108`；崩溃 → 本地日志 `app/lib/utils/debugging/crashlytics_manager.dart:11-16,27-31,42-48`；Intercom 空实现 `app/lib/utils/analytics/intercom.dart:1-24` | — |
| REQ-P1-13 | 不得对公网做连通性探测 | OWN-1217 | 仅连接本地回环 | **违背** | `app/lib/services/connectivity_service.dart:190-197` 硬编码 `one.one.one.one` / `captive.apple.com`；条件为 `privateProbe && base.host != 'api.omi.me'`，而 prod profile 下 `privateProbe=false` → 即使基址是回环也走公网分支 | M17 |
| REQ-P1-14 | 残留的云身份配置应清理 | OWN-1217 | 环境配置层不再携带 Firebase 概念 | **违背（残留）** | SDK 已移除（`app/pubspec.yaml:12-150` 无 firebase_*/posthog/intercom），但配置层仍在：`app/lib/env/env.dart:10-18,139`（emulator host/port）、`:167-175`（`validateFirebaseProject`）、`app/lib/env/environment_profile.dart:10,12,18,20,26,28,34,36`（`firebaseProjectId` / `usesFirebaseAuthEmulator`）、`app/lib/startup/local_dev_reachability.dart:31-49` | M17 |

---

## B. 定位支柱二：软件本身免费

| ID | 需求描述 | 来源 | 验收标准 | 当前状态 | 证据 file:line | 对应任务 |
|---|---|---|---|---|---|---|
| REQ-P2-01 | 无付费墙、无试用、无订阅升级入口 | OWN-1217 | 小蜗构建内不出现任何购买 CTA | **部分**（仅隐藏） | 总闸 `app/lib/providers/usage_provider.dart:62-66` = **门控依赖构建 define**；Home 付费墙组件 `app/lib/pages/home/page.dart:182`（`localFork ? null : MyUpgrader(...)`）；购买 CTA 按钮仍在包内：`app/lib/pages/on_device/free_cap_sheet.dart:10,70-73`（`l10n.upgradeToPro`）、`app/lib/pages/on_device/on_device_at_cap_sheet.dart:13`；付费墙调度器 `app/lib/widgets/freemium_switch_dialog.dart:41,51,88,143` | M17 |
| REQ-P2-02 | 「套餐与用量 / 升级 / 推荐返利」面彻底移除（页面、模型、API 客户端全删） | OWN-1217 | 仓库中不存在对应页面与端点 | **违背** | 隐藏集合仅隐藏入口：`app/lib/pages/settings/settings_search_index.dart:57-66`；页面仍在：`app/lib/pages/settings/usage_page.dart:36-56,443,649-724`、`app/lib/pages/referral/referral_page.dart:46,157`、`app/lib/pages/settings/widgets/plans/plan_display_name.dart:10-27`；模型仍在：`app/lib/models/plan_storefront.dart:9-45`、`app/lib/models/subscription.dart:13-24` | M17 |
| REQ-P2-03 | 创作者收款（Stripe Connect / PayPal）路径移除 | OWN-1217 | 小蜗构建中不可见、不可达 | **违背（门控缺失，最严重）** | `creatorPayouts` **不在** `localForkHiddenDestinations`（`app/lib/pages/settings/settings_search_index.dart:57-66`）→ `app/lib/pages/settings/settings_destinations.dart:139-140` 路由到 `PaymentsPage`；入口行 `app/lib/pages/settings/developer.dart:401-407`；页面 `app/lib/pages/payments/payments_page.dart:16,26-30`（initState 直接 `getPaymentMethodsStatus()`）、`app/lib/pages/payments/stripe_connect_setup.dart:17,220`（`https://stripe.com/connect-account/legal`）；端点 `app/lib/backend/http/api/payments.dart:11,30,46,65,85,106,125` | **M17（最高优先级）** |
| REQ-P2-04 | 计费端点客户端移除 | OWN-1217 | 不存在 checkout / upgrade / cancel / portal 端点 | **违背** | `app/lib/backend/http/api/payment.dart:24`（checkout-session）、`:111`（取消订阅）、`:188`（upgrade-subscription）、`:251`（available-plans）、`:268`（customer-portal）、`:309`、`:342`；调用方法在 `app/lib/providers/usage_provider.dart:922,952,982,1012`（**方法体内无任何 localFork 判断**） | M17 |
| REQ-P2-05 | 推荐返利活动彻底移除 | OWN-1217 | 无 referral API、无返利文案 | **违背** | `OMI_MOBILE_REFERRAL_CAMPAIGN` 默认 **true**：`app/lib/backend/http/api/referrals.dart:11`；端点 `app/lib/backend/http/api/referrals.dart:16,150`；49 个 ARB 全量保留 `referral*` / `referralCampaign*` 文案 | M17 |
| REQ-P2-06 | 订阅读取不得在启动时无条件发生 | OWN-1217 | 小蜗构建不请求 `v1/users/me/subscription` | **违背** | 启动即跑：`app/lib/core/app_shell.dart:447`（`_subscriptionReady = …fetchSubscription()`）；端点 `app/lib/backend/http/api/users.dart:729`；另有 `app/lib/pages/home/plan_refresh_on_resume.dart:40` 回前台再读 | M17 |
| REQ-P2-07 | 付费相关 l10n 文案清理 | OWN-1217 | ARB 中无 plan/subscription/payment/referral 类 key | **违背** | `upgrade` / `paywall*` / `referral*` / `subscription*` / `plansAndBilling` / `payment*` / `premiumMinutes*` 在 **49 个 `app_*.arb` 与 49 个 `app_localizations_*.dart`** 中同时存在（例：`app/lib/l10n/app_en.arb:15872` `connectAnAgent` 同量级条目；`app/lib/l10n/app_zh.arb:4543` `referralAffiliate`） | M17 |
| REQ-P2-08 | 「小蜗移动端不售出任何套餐」应写成锁定的 invariant | OWN-1217 | `product/invariants/` 存在对应条目 | **未实现** | `product/invariants/README.md:48-74` 共 24 条，**无一条**与付费/订阅/权益/试用/推荐相关；现存唯一沾边处是 `product/invariants/mobile-ux-contract.md:29` 的示例文案「Free plan」 | M17 |
| REQ-P2-09 | 付费墙/试用墙相关实验文档不得被误当规范 | OWN-1217 | 过期文档删除或标注归档 | **违背** | `product/experiments/onboarding-trial-paywall-after-connect.md` 自称「code is in the app, dormant」，但其读取方 `app/lib/services/experiments/onboarding_trial_paywall_placement.dart` **已不存在**（`product/feature-flag-registry.md:556` 记录 2026-12-11 删除）；`product/experiments/paywall-variant.md` 描述的 `PaywallRouter` / `PlansSheet` 也**已不存在**（仅 `app/lib/pages/settings/widgets/plans/plan_display_name.dart` 残留） | M17 |
| REQ-P2-10 | 公平使用/限流类配额面应与付费面一并定性 | OWN-1217 | 明确保留或移除 | **待验证** | `app/lib/pages/settings/fair_use_page.dart:64,168-201`（日/3 日/周时长上限）+ `app/lib/pages/settings/usage_page.dart:485-540` 横幅，`app/lib/backend/http/api/users.dart:1140`（`v1/fair-use/status`）——**非付费但属配额**，需产品定性 | M17 |

---

## C. 定位支柱三：提供本地模型

| ID | 需求描述 | 来源 | 验收标准 | 当前状态 | 证据 file:line | 对应任务 |
|---|---|---|---|---|---|---|
| REQ-P3-01 | 端侧模型经供应商卡片下载 | OWN-1217 | 卡片可下载、可激活、可路由 | **符合** | 卡片页 `app/lib/pages/settings/provider_cards_page.dart:26-73,854-898,902-947`；卡片定义 `tools/flutter_backend/lib/src/provider_catalog.dart:106-282`；下载队列 `app/lib/local_backend/model_bootstrap.dart:9-40,69-89`；激活判定 `tools/flutter_backend/lib/src/provider_router.dart:65-97`（**无付费档/权益/账号校验**，`requiresKey: false`） | — |
| REQ-P3-02 | 端侧 STT 模型全部经卡片下载 | OWN-1217 | 所有端侧 ASR 模型都在卡片上 | **部分** | 卡片体系：`local-whisper` `app/lib/local_backend/on_device_models.dart:44-49`、`local-sensevoice` `:50-61`；**另一套转录页体系不在任何卡片上**：`app/lib/services/on_device/asr_model_catalog.dart:91-156`（Parakeet v3≈670,835,804 B、SenseVoice 237,431,441 B、Whisper small≈375,485,327 B），且下载走 huggingface.co **未走 hf-mirror**（`asr_model_catalog.dart:6`） | M17 |
| REQ-P3-03 | 端侧 LLM 引擎换代（Cactus + flutter_edge_ai，Qwen3.5 0.8B/2B） | SPEC-1202（已批准） | `local-llm` 卡列出四档，默认 Edge 0.8B | **符合** | 注册表 `app/lib/local_backend/local_llm_models.dart:80-141` 四档（id/引擎/体积/sha256/镜像 URL）；下载 / 就绪 / 删除 `:209-231,416-427`；两个 backend `app/lib/local_backend/local_llm_backends.dart:58`（Edge，llamadart 经 flutter_edge_ai）、`:201`（Cactus int4）；surface 按 id 前缀分派 `app/lib/local_backend/local_llm_surface.dart:23`；catalog `tools/flutter_backend/lib/src/provider_catalog.dart:197` 标签「本地 LLM (端侧)」，`staticModels['llm']` 四档同序；依赖 `app/pubspec.yaml:148-151` | — |
| REQ-P3-04 | 端侧 KWS 模型可下载且唤醒词可配置 | OWN-1217 / SPEC-1130 §4.4 | 卡片可下 KWS 模型、预设+自定义唤醒词 | **部分** | 模型与卡片在：`app/lib/local_backend/on_device_models.dart:131-143`（仅 k2-fsa GitHub release，32,654,866 B 下载 / ≈5 MB 落盘）；唤醒词引擎在：`app/lib/local_backend/wake_word.dart:3-13`（默认「小蜗助手」/拼音 tokens）、`app/lib/pages/settings/wake_word_editor.dart:10`；**但唤醒本身未接线**（见 REQ-P1-05） | **M15** |
| REQ-P3-05 | 卡片下载应有磁盘余量与体积上限保护 | OWN-1217 | 低存储设备下载前拦截 | **违背** | 卡片链路无校验：`app/lib/local_backend/model_bootstrap.dart:69-89` → `app/lib/local_backend/on_device_models.dart:186-260`；余量校验只存在于转录页：`app/lib/pages/settings/transcription_settings_page.dart:1419-1428,1546-1555`（阈值 1.2×） | M17 |
| REQ-P3-06 | 模型下载应支持断点续传 | OWN-1217 | 中断后能续传 | **部分** | 卡片下载无续传，逐镜像重下、失败删半成品：`app/lib/local_backend/on_device_models.dart:246-262`；转录页 sherpa 链路有（HTTP Range + SHA-256 + 退避）：`app/lib/services/on_device/sherpa_on_device_model.dart:26,365-395` | M17 |
| REQ-P3-07 | 模型释放磁盘的入口 | OWN-1217 | 用户可删除已下模型 | **未实现** | `deleteOnDeviceModel`（`app/lib/local_backend/on_device_models.dart:306-315`）**全 app 无调用方**；卡片页无删除 UI（spec §4.5 同样注明「当前卡片页没有删除模型的 UI，本次不新增」） | M17 |
| REQ-P3-08 | 端侧 LLM 视觉档位不得暴露为可选（无下载器） | OWN-1217 | 卡片只列可下载模型 | **符合** | 卡片已无 `staticModels['vision']`：`tools/flutter_backend/lib/src/provider_catalog.dart:197` 只列 `staticModels['llm']` 四档（都有下载器）。视觉权重仍无下载器，故端侧视觉调用只会失败并回退云端（`app/lib/local_backend/local_llm_surface.dart` 的 describeImage 只读 `vlm/`，无下载路径） | — |
| REQ-P3-09 | 本地 LLM 目录与转录页模型目录应统一，避免双份占用 | OWN-1217 | 同一模型不落两份 | **部分** | 卡片落 `<app support>/models/`（`app/lib/local_backend/on_device_models.dart:334-352`）；转录页落 `<app support>/models/sherpa/<id>/` 且同一时刻只保留一个（`app/lib/services/on_device/sherpa_on_device_model.dart:106-107,242-250`） | M17 |

---

## D. 定位支柱四：复用系统已有功能

| ID | 需求描述 | 来源 | 验收标准 | 当前状态 | 证据 file:line | 对应任务 |
|---|---|---|---|---|---|---|
| REQ-P4-01 | TTS 优先复用系统引擎 | OWN-1217 | 默认 TTS 不自建神经模型 | **符合** | 系统 TTS：`app/lib/local_backend/on_device_surfaces.dart:189-241`（`FlutterTts`）、`app/lib/services/voice_playback/omi_voice_playback_service.dart:82-87`；默认 TTS 主路为本地卡 `local-tts`：`tools/flutter_backend/lib/src/provider_catalog.dart:162-173`，`provider_settings.dart:208` | — |
| REQ-P4-02 | STT 优先复用系统识别器 | OWN-1217 | 系统 ASR 为默认主路 | **符合** | `app/lib/local_backend/system_asr_surface.dart:14-98`（MethodChannel `com.omi/system_asr`）；`app/android/app/src/main/kotlin/com/friend/ios/a11y/SystemAsrPlugin.kt:39-185`；默认主路 `provider_settings.dart:205` | — |
| REQ-P4-03 | 复用系统无障碍能力实现读屏 | OWN-1217 | 不自造 OCR/读屏栈 | **符合** | `app/lib/services/accessibility/accessibility_reader_service.dart`；Android `app/android/app/src/main/kotlin/com/friend/ios/a11y/`；app/AGENTS.md「MethodChannel (Phone accessibility & system ASR)」 | — |
| REQ-P4-04 | 复用系统通知与前台服务 | OWN-1217 | 不自建通知通道 | **符合** | `app/android/app/src/main/AndroidManifest.xml:98-121,217-250`（FGS：`location|shortService`、`microphone`、`connectedDevice`、`dataSync|shortService`；`NotificationOnKillService`）；`app/lib/pages/home/page.dart:143-147`（`NotificationService.instance.register()`） | — |
| REQ-P4-05 | 不并存两套同能力实现 | OWN-1217 | 每项能力单一实现 | **部分** | 系统 TTS（`flutter_tts`）与 sherpa Melo 神经 TTS（`app/lib/local_backend/sherpa_tts_surface.dart:28-75`）并存；两套端侧 ASR 模型体系并存（见 REQ-P3-02）；Android 无障碍既有 `com.omi/accessibility` 又有设备工具 `com.omi.device_tools`（`app/AGENTS.md`） | M17 |
| REQ-P4-06 | 常驻服务应最小化 | OWN-1217 | 后台无无用常驻 | **部分** | 常驻项：BLE 设备服务无条件启动（`app/lib/services/services.dart:66-69`）；手机麦泵常驻（`app/lib/services/phone_mic/phone_batch_mic_pump.dart:122,150-170`）；挂件环存对账（`app/lib/services/wals/pendant_ring_custody.dart`）；四种 FGS 类型常驻 | M17 |
| REQ-P4-07 | 模型与资产磁盘占用可控 | OWN-1217 | 包内不含大模型 | **符合** | APK 内置资产仅 5.6 MB：`app/assets/`（`du -sh`），其中 `app/assets/models/silero_vad.onnx` 2.2 MB、`app/assets/images/` 3.0 MB；大模型一律运行时下载至 `<app support>/models/`（`app/lib/local_backend/on_device_models.dart:334-352`） | — |
| REQ-P4-08 | 已移除功能的资源资产应一并清理 | OWN-1217 | 包内无集成/竞品 logo | **违背** | 仍在包内：`app/assets/agent_logos/`、`app/assets/integration_app_logos/`、`app/assets/competitor-logos/`（`app/pubspec.yaml` assets 段）；他牌硬件图 `app/assets/images/omi-glass.png`、`limitless.png`、`omi-devkit-without-rope.png` | M17 |
| REQ-P4-09 | 响应时间：主路径不得同步重活 | OWN-1217 | UI 不卡 | **待验证** | 仓库有 perf 工具链（`app/tool/perf_gate.sh`、`app/tool/perf_device_run.sh`、`app/integration_test/perf/`），但本次未跑基准，**无数据不下结论**；可审计基线见 `app/AGENTS.md`「Performance」 | M17（先建基线） |

---

## E. 安全与隐私

| ID | 需求描述 | 来源 | 验收标准 | 当前状态 | 证据 file:line | 对应任务 |
|---|---|---|---|---|---|---|
| REQ-SEC-01 | 小蜗构建不出现登录/账号页 | OWN-1217 | 首次启动直接进本地引导 | **符合** | `app/lib/mobile/mobile_app.dart:59-67`（`if (localFork) { … LocalForkOnboardingFlow() … HomePageWrapper() }`）；`app/lib/pages/onboarding/wrapper.dart:341`（`showUseDifferentAccount: !localFork`）；隐藏集合含 `profile`/`signOut`/`deleteAccount`（`settings_search_index.dart:57-66`） | — |
| REQ-SEC-02 | 使用固定本地身份，不与他人账号混用 | OWN-1217 | uid 恒为 `local-dev-user` | **符合** | `app/lib/env/local_fork.dart:8`；`app/lib/env/local_fork_auth.dart:10-38`（`localForkIdentityAction`/`ensureLocalForkSignedIn`）；`app/lib/main.dart:302-304` | — |
| REQ-SEC-03 | 第三方 OAuth 授权流程移除 | OWN-1217 | 无外部授权页/回调 | **违背** | Deep link OAuth 回调分派**无条件注册**：`app/lib/core/app_shell.dart:57-72,168-235`（todoist/asana/google-tasks/clickup/google_calendar）；集成服务目录 `app/lib/services/integrations/`（14 个文件）**零 localFork 守卫**；`app/lib/core/app_shell.dart:34-38` 无条件 import | M17 |
| REQ-SEC-04 | 对外链接只指向本项目域名 | OWN-1216 | 用户可见界面无 omi.me / omi.ai / basedhardware | **部分** | 已改：帮助与隐私指向 `xiaowozhushou.icu`（`app/lib/pages/settings/settings_destinations.dart:186-190`、`app/lib/providers/auth_provider.dart:154-155`）；**仍留**：`app/lib/pages/shop/omi_shop.dart:20-21`（`Uri.https('www.omi.me','/products/omi',…)`）、`:105` `openOmiShop`（主 URL 已是 `xiaowozhushou.icu`，但硬件页仍指上游）；可达入口：`app/lib/pages/capture/connect.dart:33`、`app/lib/pages/onboarding/complete_screen.dart:114`、`app/lib/pages/settings/device_settings.dart:353` | M17 |
| REQ-SEC-05 | 集成/连接智能体面彻底移除（设置、首页、对话详情、任务页、开发者页） | OWN-1217 | 相关入口与页面全部不存在 | **违背** | 详见配套报告 a 节「集成/智能体面」清单；代表点：`app/lib/pages/settings/settings_drawer.dart:188,196`（仅入口隐藏）、`app/lib/pages/conversation_detail/page.dart:1318-1329`（「询问这段对话」→ ChatGPT，**门控缺失**）、`:1297-1305`（「链接事件」行仍可见，处理器守卫在 `:995`）、`app/lib/pages/settings/developer.dart:58`（打开即拉 MCP 密钥，**门控缺失**）、`app/lib/pages/settings/settings_search_index.dart:318-329`（MCP/Developer API 搜索条目指向**未隐藏**的 `developer`）、`:260-266`（「连接智能体」搜索条目别名含 `mcp`/`claudeCode`） | M17 |
| REQ-SEC-06 | 启动时不得发起集成/订阅网络请求 | OWN-1217 | 冷启动无 `v1/integrations`/`v1/task-integrations`/`v1/users/me/subscription` | **违背** | `app/lib/core/app_shell.dart:448`（`TaskIntegrationProvider().loadFromBackend()`）、`:451`（`IntegrationProvider().loadFromBackend()`）、`:445`（`AppProvider().setAppsFromCache()`）、`:447`（`fetchSubscription()`）——**全部无 localFork 判断**；端点 `app/lib/backend/http/api/integrations.dart:31`、`app/lib/backend/http/api/task_integrations.dart:31` | M17 |
| REQ-SEC-07 | 隐私政策与使用说明指向本项目 | OWN-1216 | 无上游链接 | **符合** | `app/lib/providers/auth_provider.dart:154-155`；`app/lib/pages/settings/settings_destinations.dart:186-190`；B16 实测打开 `https://xiaowozhushou.icu/docs/`（`~/xw-test-refresh/runs/B16/report.md` §4） | — |
| REQ-SEC-08 | 声音资产不出设备 | OWN-1217 | 声纹只存向量，原始音频即删 | **符合** | `app/lib/local_backend/owner_voiceprint.dart:16-40`（只存 embedding/dim/createdAt/sampleSeconds）；原始 PCM 计算后即删（SPEC-1130 §4.2 一致） | M15 |
| REQ-SEC-09 | 门控隐藏不得被误当作移除 | OWN-1217 | 隐藏面必须在测试中显式豁免并登记 | **部分** | 仓库已有该豁免机制：`app/test/fork_lane_exclude.txt:10-12` 注释明确「settings_search_index hides the account/plan/referral/integration destinations under OMI_LOCAL_FORK」；第 18 行起排除 `test/unit/settings_connect_agent_test.dart`、`test/widgets/task_delivery_test.dart`、`test/widgets/task_export_destination_test.dart`——**该清单本身就是「门控=隐藏」的书面证据** | M17 |

---

## F. 引导与首次运行

| ID | 需求描述 | 来源 | 验收标准 | 当前状态 | 证据 file:line | 对应任务 |
|---|---|---|---|---|---|---|
| REQ-ONB-01 | 小蜗首次运行引导不含账号步骤 | OWN-1217 | 3 步或更少，无登录 | **部分** | `app/lib/pages/onboarding/local/local_fork_onboarding_flow.dart:80-118`（隐私 → 供应商卡片 → 主人声纹）；`app/lib/mobile/mobile_app.dart:59-63` **M14 分支 `fix/m14-onboarding-cleanup` 已删除 `app/lib/pages/onboarding/local/local_fork_onboarding_flow.dart`**（143 行）并改由 `app/lib/mobile/mobile_app.dart` 的 `opensOnboardingWrapper(localFork: localFork)` 统一路由到 Pocket 流程；当前主线仍是 3 步引导。 | — |
| REQ-ONB-02 | 引导三步顺序：隐私声明 → 供应商选择 → 主人声纹 | SPEC-1130 §4.1 | 顺序固定、可恢复、可跳过 | **部分** | `app/lib/pages/onboarding/local/local_fork_onboarding_flow.dart:44-56`（`_restoreStep`/`_go`/`_complete`）、`:80-118`（`switch (_step)`）；步骤恢复键 `localOnboarding/step` **M14 分支已用 Pocket 流程取代 SPEC-1130 §4.1 的三步流程**（`pocket_onboarding_flow.dart`、`pocket_pairing_step.dart`、`pocket_wake_step.dart`、`wrapper.dart` 同批改动），即该 spec 的流程章节已被 M14 取代；声纹步骤 `owner_voiceprint_step.dart` 仍保留。 | M15（声纹门禁落地时） |
| REQ-ONB-03 | 引导文案：单机应用，经蓝牙连接耳机/助听器/人工耳蜗 | OWN-1216 第 1 条 | 用户可见文案一致 | **符合** | `app/lib/l10n/app_zh.arb:4010`（`firstCaptureConnectDescription`）、`:4786`（`pairingWakeStepLight`）、`:2437`、`:3731`；英文 `app/lib/l10n/app_en.arb:15816,19516` | — |
| REQ-ONB-04 | 引导不得出现「Sam」等其它代称 | OWN-1216 第 2 条 | 用户可见处无 Sam | **符合** | `app/lib/` 下 `\bSam\b` 零命中（仅 `app/lib/l10n/app_en.arb:15492,16028,19173,19189` 的 description 字段提及，属开发者备注非用户可见） | — |
| REQ-ONB-05 | 引导内不得出现上游官网链接 | OWN-1216 第 3 条 | 无 omi.ai / basedhardware / omi.me | **部分** | 用户可见文案已改为 `xiaowozhushou.icu`（B16 实测确认）；但 **`app/lib/pages/shop/omi_shop.dart:20-21` 仍构造 `www.omi.me/products/omi`**，且经 `app/lib/pages/capture/connect.dart:33` 可达（见 REQ-SEC-04） | M17 |
| REQ-ONB-06 | 蓝牙列表显示设备名而非 MAC/UUID | OWN-1216 第 4 条 | 列表显示可读名 | **符合** | `app/lib/backend/schema/bt_device/bt_device.dart:262-270`（`BtDevice.name`/`id`）；B16 实测显示 `S8503_ce9189`、`S8503_a88b81`（广播名），无完整 MAC/UUID（`~/xw-test-refresh/runs/B16/report.md` §4 O4） | — |
| REQ-ONB-07 | 引导必须有简体中文（且「简体中文」项本身是中文） | OWN-1216 第 5 条 | 中文环境下整页中文 | **符合** | `app/lib/utils/language_display_names.dart:11-12`（`'zh': '简体中文'`、`'zh-CN': '简体中文（中国大陆）'`） | — |
| REQ-ONB-08 | 引导应为**纯文字**引导，不强制用户出声/录声纹 | OWN-1217（机主决策） | 首跑无需录音即可完成 | **部分** | 小蜗 3 步引导第 3 步强制跟读 3 句：`app/lib/pages/onboarding/local/owner_voiceprint_step.dart`；控制器 `app/lib/local_backend/owner_voiceprint_controller.dart:14-30`（`promptCount = 3`、`minSampleSeconds = 5`）。**注**：SPEC-1130 与 HX-144 均以「录声纹」为前提；本条按机主 2026-12-17 决策记录，**与 M15 的关系需机主确认是「改为可选」还是「以另一种方式落地」** M14 分支把配对说明改为纯文字：`app/lib/pages/onboarding/variants/pocket/pocket_wake_step.dart` 的 `PocketWakeInstructions` 注释明确「**Text only. The onboarding carries no photos**」；而声纹步骤 `app/lib/pages/onboarding/local/owner_voiceprint_step.dart` 被保留 → M14 的口径是「引导说明纯文字」而非「引导不含录音」，与 M15 不冲突（**该口径仍需机主确认**）。 | **M15（需机主裁定）** |
| REQ-ONB-09 | 引导不得展示付费/集成/推荐面 | OWN-1217 | 引导全程无购买/连接入口 | **部分** | 小蜗 3 步引导本身无付费面；但**上游 Pocket 引导**含：供应商页后接付费墙与 30 天 upsell（`app/lib/pages/onboarding/variants/pocket/pocket_onboarding_flow.dart:30-34` 注释「After the sign-up paywall (and its 30-day upsell, both owned by the wrapper…)」）、`app/lib/pages/onboarding/complete_screen.dart:114`（跳上游商城）——该流程在 `OMI_LOCAL_FORK` 缺失时会被执行（见 REQ-P1-08） | **M14** |
| REQ-ONB-10 | 引导应可恢复且跳过不阻塞 | SPEC-1130 §4.6 | 失败可跳过、可重试 | **符合** | `app/lib/pages/onboarding/local/local_fork_onboarding_flow.dart:44-56`（恢复键 + `_go`）；失败开路径见 SPEC-1130 §4.6；B17 实测（`~/xw-test-refresh/runs/B17/report.md` §3 V5）重开直达首页 | — |

---

## G. 构建身份与 CI

| ID | 需求描述 | 来源 | 验收标准 | 当前状态 | 证据 file:line | 对应任务 |
|---|---|---|---|---|---|---|
| REQ-CI-01 | 小蜗构建必须有唯一、可复现的构建入口 | OWN-1217 / GH-30 | 一条命令产出可识别的小蜗包 | **违背** | 能产出包的入口 14 个，**只有 2 个带 `OMI_LOCAL_FORK`**，且其中 1 个不是命令行出包路径：`app/setup.sh:309-345,544-604,605-650`、`app/setup/scripts/setup.ps1:131-143`、`app/scripts/profile_flutter_android.sh:137-143`、`app/tool/perf_sim_profile.sh:90-125`、`app/tool/perf_device.py:92-93`、`app/tool/perf_harness.sh:8`、`app/tool/perf_gate_runner.py:45`、`.github/workflows/mobile-app-checks.yml:493,592,709,895`、`codemagic.yaml:139-146,365-372,529-536,936-943`、`app/README.md:119-125`（**文档教出来的包是坏的**）；带 define 的仅 `app/.vscode/launch.json:10-13` 与仓库外 `~/xw-test-refresh/evidence/real-device-b15/scripts/build.sh:20-27` M14 分支已新增单一真源 `app/scripts/local_dev_dart_defines.sh`（`OMI_APP_PROFILE=local_dev` + `OMI_LOCAL_FORK=true`）并让 `app/setup.sh` 使用它，但**14 个出包入口未收口**（CI `:709`、codemagic 4 处、`app/README.md:119-125` 仍不带 define）。 | **M14** |
| REQ-CI-02 | 校验脚本必须拒绝缺 `OMI_LOCAL_FORK` 或身份不自洽的 define 组合 | OWN-1217 | 不一致组合构建即失败 | **部分** | `app/scripts/validate_mobile_build_config.sh:37-42`（flavor↔profile）、`:50-52`（profile 不匹配即拒）、`:55-57`（env 文件缺失即拒）、`:66-70`（`USE_WEB_AUTH`/`USE_AUTH_CUSTOM_TOKEN=true`）——**不校验** `OMI_LOCAL_FORK`/`OMI_EMBEDDED_BACKEND`/`OMI_API_BASE_URL`/provenance，也不校验 define 集合整体 **M14 分支已在做**：新增 `app/scripts/local_dev_dart_defines.sh` 与 `--dart-define`/`OMI_DART_DEFINES` 解析，dev 构建缺 `OMI_LOCAL_FORK` 即 exit 1、prod 构建带 `OMI_LOCAL_FORK=true` 即 exit 1；仍未校验 `OMI_EMBEDDED_BACKEND`、provenance 与 define 集合整体一致性。 | **M14** |
| REQ-CI-03 | 构建身份必须能在 App 内被看到 | OWN-1217 | 关于页可读出 flavor/profile/local-fork/git sha | **违背** | `OMI_GIT_SHA`/`OMI_GIT_DIRTY`/`OMI_BUILD_NUMBER` 的唯一消费者是遥测：`app/lib/utils/analytics/analytics_manager.dart:323-325`、`app/lib/utils/debugging/crashlytics_manager.dart:34-36`；关于页只显示平台包版本号：`app/lib/pages/settings/settings_groups.dart:461-478`（由 PackageInfo 的 version 与 buildNumber 拼成），**与 `OMI_BUILD_NUMBER` 是两套数字**，且不含 flavor/profile/local-fork/git sha M14 分支未涉及此项。 | **M14** |
| REQ-CI-04 | 启动期必须断言构建身份自洽 | OWN-1217 | 身份不符即 fail-closed | **部分** | 已有两条断言但**不覆盖 local-fork 维度**：`app/lib/env/env.dart:156-165`（`validateProfilePairing`，调用 `app/lib/main.dart:172`）、`:178-212`（`validateStartupRouting`，经 `app/lib/startup_routing.dart` 调用 `app/lib/main.dart:174`）；**`OMI_LOCAL_FORK` 相关断言不存在**，`OMI_EMBEDDED_BACKEND` 与 `localFork` 的一致性也无断言 M14 分支未在 `app/lib/main.dart` 增加 local-fork 身份断言（其校验发生在**构建期脚本**，非启动期）。 | **M14** |
| REQ-CI-05 | CI 产出的 APK 必须是小蜗构建 | OWN-1217 / GH-30 | CI 产物带正确 define | **违背** | `.github/workflows/mobile-app-checks.yml:709` — `flutter build apk --release --flavor dev --target-platform android-x64 --dart-define=OMI_APP_PROFILE=local_dev`，**只此一项 define**，无 `OMI_LOCAL_FORK`/`OMI_EMBEDDED_BACKEND` → 产出「小蜗 Dev 外观 + 上游付费门」包 M14 分支**未修改** `.github/workflows/mobile-app-checks.yml`（该文件近 200 提交 churn 10，为冲突风险最高者）。 | **M14** |
| REQ-CI-06 | `make preflight` / `make setup` 必须可用 | OWN-1217 | 在 `xiaowo-main` 上跑通 | **部分** | `Makefile:47-48` 用 `--base origin/main`，而 `origin/main` **不存在**（`origin/HEAD → origin/xiaowo-main`）；`Makefile:38-39` → `scripts/setup-refresh-main.sh:7-8` 默认 `SETUP_MAIN_BRANCH=main` → `git fetch origin main` 失败 **已被开放 PR #56 `fix/base-ref-defaults-fork` 覆盖**（`Makefile`、`scripts/setup-refresh-main.sh`、`scripts/pr_preflight_all.py`、`scripts/pre-push` 改用运行时解析的 base ref），该 PR 尚未合并。 | **M14** |
| REQ-CI-07 | 端侧 LLM 适配层换代需同步构建配置 | SPEC-1202 §4.6 | 移除 `llama_cpp_dart` 与旧 AAR 注释 | **符合** | `app/pubspec.yaml` 已无 `llama_cpp_dart`（依赖与 dependency_overrides 的本地 path 都已删，vendored `app/packages/llama_cpp_dart` 整包移除）；旧 AAR 注释已从 `app/android/app/build.gradle` 删除；新原生运行时选择写在本包 pubspec 顶层 `hooks.user_defines.llamadart.llamadart_native_runtimes: [llama_cpp]`（`app/pubspec.yaml:238-241`） | — |
| REQ-CI-08 | 上游发布的 prod 包与小蜗品牌必须对齐 | OWN-1217 | 小蜗品牌不连上游数据平面 | **违背（待产品定性）** | `codemagic.yaml:139-146,365-372,529-536,936-943` 4 处 `--flavor prod` 且**无 `OMI_APP_PROFILE`** → profile 默认 `production`（`app/lib/env/environment_profile.dart:66-69`）→ 基址 `https://api.omi.me/`；而 prod flavor 的 applicationId 已是 `icu.xiaowozhushou.app`、app_name「小蜗助手」（`app/android/app/build.gradle:90-103`）→ **品牌与数据平面错配** | M14（**需机主决策**：是否继续发布） |

---

## H. M14 / M15 覆盖项（机主已批准或已在办）

| ID | 需求描述 | 来源 | 验收标准 | 当前状态 | 证据 file:line | 对应任务 |
|---|---|---|---|---|---|---|
| REQ-MW-01 | M14：构建配置修复——唯一入口 + 严格校验 + 身份显性化 + 启动断言 | OWN-1217 / GH-30 | 见 REQ-CI-01..04 | **未实现** | 见 REQ-CI-01/02/03/04 证据 M14 分支 `fix/m14-onboarding-cleanup` 已在做其中一部分（canonical define 脚本 + 校验器），但 About 身份显示、启动断言、单一出包入口仍未做。 | **M14** |
| REQ-MW-02 | M14：CI 构建产物必须为小蜗身份 | OWN-1217 / GH-30 | CI APK 带 `OMI_LOCAL_FORK` | **违背** | `.github/workflows/mobile-app-checks.yml:709`（详见 REQ-CI-05） M14 分支**未动** CI 工作流（见 REQ-CI-05）。 | **M14** |
| REQ-MW-03 | M14：引导五项（HX-143）落地 | OWN-1216 / HX-143 | 五条裁定全部满足 | **部分（4/5）** | 条 1 文案 `app/lib/l10n/app_zh.arb:4010,4786` ✅；条 2 Sam `app/lib/` 零命中 ✅；条 3 链接 **部分**（`app/lib/pages/shop/omi_shop.dart:20-21` 残留上游商城）⚠️；条 4 设备名 `app/lib/backend/schema/bt_device/bt_device.dart:262-270` + B16 实测 ✅；条 5 简体中文 `app/lib/utils/language_display_names.dart:11-12` ✅ M14 分支同批新增 `app/test/unit/bt_device_scan_list_labels_test.dart`（设备名）与 `app/test/widgets/pairing_help_link_test.dart`（链接）覆盖第 3、4 条。 | **M14**（第 3 条收尾） |
| REQ-MW-04 | M15：常驻唤醒监听 + 主人声纹门禁（HX-144，机主已批准） | HX-144 / SPEC-1130 §4.3 | 命中唤醒词开聊天语音；无声纹不开唤醒 | **未实现** | spec 要求的服务 `app/lib/services/wake/wake_word_listener.dart` **不存在**（`app/lib/services/wake/` 目录不存在）；`SherpaKws` 无生产调用方（`app/lib/local_backend/sherpa_kws_surface.dart:22-113`）；开关 `app/lib/backend/preferences.dart:982-983` 只落盘；声纹侧已有基础：`app/lib/local_backend/owner_voiceprint.dart:81-166`、`app/lib/pages/settings/owner_voiceprint_page.dart`、`app/lib/pages/onboarding/local/owner_voiceprint_step.dart:106`（写 `ownerVoiceprintRecorded`） M15 分支 `HXhlx/m15-wake-owner-gate` 目前**与 origin/xiaowo-main 同点、零提交**，尚未开工。 | **M15** |
| REQ-MW-05 | M15：主人声纹作为唤醒前置条件 | HX-144 | 无声纹时唤醒不启动 | **部分** | 依赖项已就绪：`app/lib/backend/preferences.dart:985-986`（`ownerVoiceprintRecorded`）、`app/lib/local_backend/owner_voiceprint.dart`（向量持久化）、`app/lib/pages/settings/owner_voiceprint_page.dart:36`（删除时清标志）；**但唤醒链路本身未实现**（REQ-MW-04） M15 分支 `HXhlx/m15-wake-owner-gate` 目前零提交；M14 分支保留了 `owner_voiceprint_step.dart`，声纹入口未被取消。 | **M15** |
| REQ-MW-06 | M16：定位审核 + 需求规格表（本文件） | OWN-1217 | 产出需求表与审核报告 | **符合** | 本文件 + `.agent-brief/m16-positioning-audit.md` | **M16** |

---

## I. 状态汇总

| 类别 | 符合 | 部分 | 违背 | 未实现 | 待验证 | 小计 |
|---|---|---|---|---|---|---|
| A 支柱一 纯本地/无硬件 | 2 | 2 | 9 | 1 | 0 | 14 |
| B 支柱二 免费 | 0 | 1 | 7 | 1 | 1 | 10 |
| C 支柱三 本地模型 | 1 | 4 | 2 | 2 | 0 | 9 |
| D 支柱四 复用系统 | 5 | 2 | 1 | 0 | 1 | 9 |
| E 安全与隐私 | 4 | 2 | 3 | 0 | 0 | 9 |
| F 引导 | 5 | 5 | 0 | 0 | 0 | 10 |
| G 构建身份与 CI | 0 | 3 | 4 | 1 | 0 | 8 |
| H M14/M15 | 1 | 2 | 1 | 2 | 0 | 6 |
| **合计** | **18** | **21** | **27** | **7** | **2** | **75** |

> 说明：「部分」项中，**REQ-CI-02 / REQ-CI-06 / REQ-ONB-01 / REQ-ONB-02 / REQ-ONB-08** 已计入 M14 分支 `fix/m14-onboarding-cleanup` 与开放 PR #56 的在途修复；REQ-CI-06 的修复在 PR #56（未合并）。

> 「待验证」两项：REQ-P1-03（系统识别器是否真离线，需真机抓包）、REQ-P4-09（响应时间，需先建 perf 基线）；另 REQ-P2-10、REQ-ONB-08 为**需产品定性 / 机主裁定**，已在各自行内注明。

## J. 需求来源索引

| 来源 | 落到哪几条 |
|---|---|
| 机主 2026-12-17 四条定位 | P1-01..P1-14、P2-01..P2-08、P3-01..P3-09、P4-01..P4-08、SEC-01..SEC-05、CI-01..CI-02、CI-04 |
| 机主 2026-12-16 裁定（引导五项） | ONB-03..ONB-07、SEC-04、SEC-07、MW-03 |
| `PRODUCT.md` | P1-01、P1-02、P3-06（记忆分层与端侧检索）、P4-05 |
| `product/invariants/` | INV-UI-3 → P4-05（唯一共享原语）；INV-PERF-1 → P4-09；INV-CAP-1 → P1-09（挂件音频留存与「无硬件」定位冲突，需机主定性）；INV-AUTH-1 → SEC-01/02；INV-INT-1 / INV-AGENT-* → SEC-05（两者 path globs **只覆盖 `desktop/macos/`**，移动端删除集成面不触发其 PR 规则） |
| `docs/superpowers/specs/2026-11-30-…` | P1-05、P1-06、P3-04、ONB-01/02/08/10、MW-04/05 |
| `docs/superpowers/specs/2026-12-02-…` | P3-03、P3-08、CI-07 |
| Linear HX-143 | MW-03 |
| Linear HX-144 | MW-04、MW-05 |
| GitHub issue #30 | MW-01、MW-02、CI-01、CI-05 |
| M14 分支 `fix/m14-onboarding-cleanup`（已核实的在途范围） | CI-02（校验器扩展）、CI-01（canonical define 脚本）、P1-10（部分）、ONB-01、ONB-02、ONB-08、MW-01、MW-03 |
| M15 分支 `HXhlx/m15-wake-owner-gate`（零提交） | MW-04、MW-05、P1-05、P3-04 |
| 开放 PR #56 `fix/base-ref-defaults-fork` | CI-06 |

## K. 审计中发现的**原文与实际不一致**（供协调者订正）

| # | 交办说明原文 | 实际 | 证据 |
|---|---|---|---|
| 1 | `settings_drawer.dart:137/162/205-215` | 实际门控在 **128**（外层块）、**145-148**（planAndUsage）、**152-155**（referral）、**188**（integrations）、**196**（connectAgent） | `app/lib/pages/settings/settings_drawer.dart:128,145-148,152-155,188,196` |
| 2 | `settings_search_index.dart:57 localForkHiddenDestinations` | ✅ 确认无误（成员在 58-66，判定函数在 71-72，搜索过滤在 349/356） | `app/lib/pages/settings/settings_search_index.dart:57-66,71-72,349,356` |
| 3 | `settings_destinations.dart:57 open() 守卫` | 守卫在 **54** | `app/lib/pages/settings/settings_destinations.dart:54` |
| 4 | 「试用横幅 `settings_destinations.dart:90-91`」 | 该文件**没有 trial banner**；**86-88** 是「`upgrade` → `UsagePage`」，且注释写明「This fork sells nothing」 | `app/lib/pages/settings/settings_destinations.dart:86-88` |
| 5 | 「构建身份散落：约 10 个 define」 | 出货身份类 define 在 `app/lib/` 共 **43 个**，全仓 `fromEnvironment` 唯一名 **111 个**（其余 68 个在 `app/test/**`、`app/integration_test/**`，不入出货二进制） | `app/lib/env/local_fork.dart:5`、`app/lib/env/environment_profile.dart:57` 等 |
| 6 | 「B17 APK 缺 `OMI_LOCAL_FORK=true`」 | **本次获得独立佐证**：B16/B17 真机走的是**上游 Pocket 引导**（语言页→姓名→权限→供应商→配对），而小蜗 3 步引导（隐私→供应商→声纹）**没有语言页也没有配对页**；且 `app/lib/mobile/mobile_app.dart:59-63` 表明 localFork=true 时根本不会渲染上游 wrapper。→ 该装机 `OMI_LOCAL_FORK` **确未生效** | `app/lib/mobile/mobile_app.dart:59-63`、`app/lib/pages/onboarding/variants/pocket/pocket_onboarding_flow.dart:52-70`、`~/xw-test-refresh/runs/B16/report.md` §4 |
| 7 | 「参考范本 `desktop/context-for-claude/docs/requirements-checklist.md`」 | ✅ 文件存在，其表格为「编号 / 需求 / 状态」三列，状态值用 `DONE / PARTIAL / MISSING`，正文强调「The Status column is the author's belief at time of writing, and is exactly what an audit should distrust」 | `desktop/context-for-claude/docs/requirements-checklist.md:1-30` |
| 8 | 「`xiaowo-main` 是上游分支」 | `xiaowo-main` 是**本 fork 自己的主线**（`origin/HEAD → origin/xiaowo-main`），上游 BasedHardware/omi 的提交以 merge commit 形式进入；本仓**没有** upstream remote，`origin/main` 不存在 | `git remote -v`；`git rev-parse origin/main` → fatal |
| 9 | 「M14 在修构建配置」 | ✅ 属实但**范围比交办说明更宽**：M14 分支 `fix/m14-onboarding-cleanup` 有 2 个提交（692+/499-），除构建身份外还**删除**了 `app/lib/pages/onboarding/local/local_fork_onboarding_flow.dart`（143 行）并重排 Pocket 引导 → **SPEC-1130 §4.1 的三步引导已被取代** |
| 10 | 「M15 唤醒+主人声纹门禁（HX-144，机主已批准）」 | ✅ 属实；M15 分支 `HXhlx/m15-wake-owner-gate` 已建但**与 origin/xiaowo-main 同点、零提交**，尚未开工。声纹侧基础（`owner_voiceprint.dart` / `owner_voiceprint_page.dart` / `ownerVoiceprintRecorded`）已就绪，缺的是唤醒链路 |
| 11 | 「历史泄漏逐个修过（c40940f7c8 task-integration leaks），无系统清剿记录」 | ✅ 属实；c40940f7c8 改的是 6 个文件的**入口门控**（`action_items_page.dart`、`task_selection_action_bar.dart`、`conversation_detail/page.dart`、`home/page.dart`、`developer.dart`、`launch.json`），集成服务目录、Provider 注册与启动期拉取**至今未清**；`app/test/fork_lane_exclude.txt` 已把相关测试列为排除项 | `git show --stat c40940f7c8`；`app/lib/core/app_shell.dart:445-451` |
| 12 | 「构建身份散落：约 10 个 define + dev/prod flavor」 | 出货身份类 define 在 `app/lib/` 为 **43 个**，全仓 `fromEnvironment` 唯一名 **111 个**（其余 68 个在 `app/test/**`、`app/integration_test/**`，不入出货二进制）；flavor 为 prod/dev（Android）+ prod/dev/raybanDat（iOS） | `app/lib/env/local_fork.dart:5`、`app/lib/flavors.dart:6-8`、`app/android/app/build.gradle:90-103`、`app/ios/Runner.xcodeproj/project.pbxproj:287,351,383` |
