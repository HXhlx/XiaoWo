# 本地版三步引导:隐私声明 / 供应商选择 / 主人声纹 + 语音唤醒

日期:2026-11-30
分支:`feat/onboarding-three-pages`(基于 `windows-zh-adapt`)

## 1. 背景与目标

小蜗本地版(`OMI_LOCAL_FORK=true`)启动后,当前首次运行仍走上游 10 步引导(登录 → AI 同意 → 姓名 → 语言 → 来源 → 权限 → 引导声纹 → Setup → 完成)。本地版无账号、无自建服务器,上游步骤多数不适用。

目标:本地版启动引导至少包含 3 页,**隐私声明 → 供应商选择 → 主人声纹记录**,并落地真实语音唤醒:默认唤醒词「小蜗助手」,设置中可改,常驻(前/后台)监听移动端麦克风,命中后打开聊天语音输入。

上游(非 localFork)构建的引导流程、行为、文案一律不动。

## 2. 范围

### 在范围内

- 新的 `LocalForkOnboardingFlow`:3 步引导 + 完成即进首页,`localFork` 构建独占。
- 供应商卡片页重构为可嵌入主体(引导步骤与设置页共用)。
- 取消 `local-kws` 卡片隐藏;KWS 卡片增加唤醒词设置(预设 + 自定义 tokens)。
- 新主人声纹页:3 句跟读,本地 CAM++ embedding 存档,原始音频即删。
- `WakeWordListener`:常驻唤醒检测,复用原生 phone-mic stream 模式与 CaptureController 音频 tap。
- 设置「声纹」入口在 localFork 下改开新声纹页(重录/删除)。
- 新字符串走 l10n 流程;新逻辑配单测/组件测试。

### 不在范围内(非目标)

- 中文 → 拼音 tokens 自动转换(自定义唤醒词需手动填 tokens)。
- 声纹身份识别(区分主人/他人并打标签)——本期只存存档,不消费。
- 修改上游 10 步引导、Pigeon 契约、原生采集模块。
- 唤醒后自动开始录音对话(后台直接录音)。
- Windows/macOS 桌面唤醒词设置同步。

## 3. 现状锚点(相关代码)

| 关注点 | 位置 |
|---|---|
| 启动路由 | `app/lib/mobile/mobile_app.dart`(`MobileApp`) |
| 现有引导 | `app/lib/pages/onboarding/wrapper.dart`(10 步 TabController) |
| 隐私/同意页 | `app/lib/pages/onboarding/ai_consent_widget.dart` |
| 本地身份 | `app/lib/env/local_fork.dart`、`app/lib/env/local_fork_auth.dart`(`ensureLocalForkSignedIn`,main 启动时已签入) |
| 供应商卡片 | `app/lib/pages/settings/provider_cards_page.dart`;后端 `tools/flutter_backend/lib/src/provider_settings.dart`、`provider_catalog.dart` |
| KWS | `app/lib/local_backend/sherpa_kws_surface.dart`(`kKwsKeywords` 写死)、`app/lib/backend/preferences.dart`(`kwsEnabled`)、`local_backend/on_device_models.dart`(`local-kws`) |
| 声纹嵌入模型 | sherpa_onnx `SpeakerEmbeddingExtractor`;`local-diar` 下载内含 `embedding.onnx`(CAM++) |
| 手机麦服务 | `app/lib/services/services.dart`(ArbitratedMic,owner `conversation`)、`app/lib/services/mic/native_mic_recorder_service.dart`(stream/batch,自带 FGS 与后台音频) |
| 采集控制器 | `app/lib/services/capture/capture_controller.dart`(phoneMic tap:`addPhoneMicAudioListener`;起停:`_startPhoneSessionBody`/`_stopPhoneLiveBody`/`_stopPhoneBatchBody`) |
| 聊天语音入口 | `app/lib/pages/home/page.dart` `openChatSheet(context, ChatPage(isPivotBottom:false, autoStartVoice:true))` |
| 设置声纹入口 | `app/lib/pages/settings/settings_destinations.dart` `openVoiceProfile` |

## 4. 设计

### 4.1 流程与路由

`MobileApp` 在 localFork 且 `SharedPreferencesUtil().onboardingCompleted == false` 时渲染 `LocalForkOnboardingFlow`,不再走 `OnboardingWrapper`。已完成的 localFork 用户直接进 `HomePageWrapper`(同时尊重既有权限门)。

`LocalForkOnboardingFlow` 三页,顺序固定:

1. **隐私声明**:复用 `AiConsentWidget`(`showUseDifferentAccount:false`)。点「同意并继续」写 `aiConsentGiven=true`,进入第 2 页。
2. **供应商选择**:嵌入重构后的 `ProviderCardsView`。操作与设置页一致(激活卡片、填 key、下载模型)。提供「稍后设置」跳过。
3. **主人声纹**:新 `OwnerVoiceprintStep`,见 4.2。含「启用语音唤醒」开关(默认开)。完成后写 `ownerVoiceprintRecorded`,置 `onboardingCompleted=true` 进首页;跳过 → 声纹未录、唤醒不启动。

步骤恢复:persist `localOnboarding/step`(第 2、3 页可恢复)。已给同意但未完成引导 → 按 step 恢复到供应商或声纹页。三页共用 `OnboardingStepLayout`(沿用 wrapper 的背景图/进度点能力,自建轻量步骤状态,不再塞进 wrapper 的 TabController 与 `kProgressSteps` 索引)。

完成逻辑复用现有语义:本地后端 `OnboardingSyncRuntime.enqueue(completed:true)`(尽力而为,失败不阻塞),`onboardingCompleted=true`、`permissionsCompleted=true`,`routeToPage(HomePageWrapper, replace:true)`。

### 4.2 主人声纹页

- 3 句固定跟读句(含一次唤醒词例句,如「小蜗助手,今天几号?」「我正在设置主人声纹,请记住我的声音。」「今天天气不错,我们开始吧。」)。
- 录制用 `ServiceManager.instance().mic`(flutter_sound,16k PCM,与引导声纹页同一路径);每句需 ≥5 秒(上限 15 秒),可重录;页内显示实时音量。
- 所需模型:`local-diar` 包内 `embedding.onnx`(CAM++ 说话人嵌入)。未下载 → 页内提示并调 `models.downloadOnDeviceModel('local-diar')`(34 MB,带进度);下载失败可跳过,不阻塞引导。
- 嵌入计算:每句 `SpeakerEmbeddingExtractor`(sherpa_onnx 2.0.3 已提供)逐句提取 → L2 归一化 → 平均为一支 512 维向量(维度取自 `extractor.dim`)。
- 持久化:`<app support>/voiceprint/owner.json`,含 `{version, dim, embedding: float[], createdAt, sampleSeconds}`。原始 PCM/WAV 算完即删。不转写、不建记忆、不传远端。
- 隐私文案:说明「音频仅在本机计算,完成即删,只保留声纹向量」。

### 4.3 唤醒监听 `WakeWordListener`

单例服务(`app/lib/services/wake/wake_word_listener.dart`),在根 `AppShell` 挂载时 `start()`、卸载时 `stop()`;引导完成、开关切换、声纹重录/删除后调用 `refresh()` 重新评估条件。退登时停止。

**启动条件(全部满足):**
- `localFork` 构建;
- `onboardingCompleted` 且 `ownerVoiceprintRecorded`;
- `kwsEnabled == true`;
- `local-kws` 模型已下载(`isOnDeviceModelDownloaded`)。

任一不满足 → 不启动,静默。模型缺失不阻塞任何路径(失败开)。

**运行时:**
- 空闲态:以 `ServiceManager.phoneMic.start(stream)` 独占原生流(自带 FGS 通知 + 后台音频,零原生/Pigeon 改动),帧喂给 `SherpaKws`。
- 会话态:电话/录音会话占用麦克风时 `suspend`:停止自身流,改订阅 `CaptureController.addPhoneMicAudioListener` 的帧继续喂 KWS。会话结束 `resume`:重新独占流。录音进行中命中唤醒词**不触发**,避免打断会话。
- 命中:`threshold=0.25`,冷却 2500ms(防止自触发/连发)。
  - 前台:经 `globalNavigatorKey` 调 `openChatSheet(context, ChatPage(isPivotBottom:false, autoStartVoice:true))`。
  - 后台:iOS/Android 均禁止程序后台拉起界面 → 发本地通知「小蜗已唤醒,点击继续」,写 pending 标记;app 回前台(通知点击或手动)消费标记并开聊天语音。
- 唤醒词 keywords 每次启动从设置动态生成(见 4.4),不再写死 `kKwsKeywords`。

**协调点(v1 范围):** `CaptureController._startPhoneSessionBody` 与 `_startPhoneMicBatchBody` 启动前调 `WakeWordListener.suspendForCapture()`,`_stopPhoneLiveBody`/`_stopPhoneBatchBody` 停止后调 `resumeAfterCapture()`。suspend 是幂等的;会话期间始终有帧可通过 tap 订阅流向 KWS。

### 4.4 供应商页与唤醒词设置

- `ProviderCardsPage` 拆出无 Scaffold 的 `ProviderCardsView`(state 与逻辑整体下移);设置页 = `Scaffold + AppBar + ProviderCardsView`,引导步骤 = `OnboardingStepLayout + ProviderCardsView`。`provider_cards_page_test` 保持绿。
- `_hiddenProviderCardIds` 移除 `local-kws`:卡片可下载 KWS 模型、开唤醒开关、编辑唤醒词。
- 唤醒词设置(存 `SharedPreferencesUtil`):
  - `wakeWordDisplay`,默认 `小蜗助手`;`wakeWordTokens`,默认 `x iǎo w ō zh ù sh ǒu`。
  - UI:预设 chips(小蜗助手 / 小蜗 / 小蜗同学 / 开始收音)+ 高级自定义(显示名 + tokens 两个输入框)。模型在场时校验 tokens 音节是否在 `tokens.txt` 中,无效则拒存并提示。
  - `SherpaKws` 改为从这两项生成 keywords 行:`"$tokens @$display\n"`。
- 设置「声纹」(`openVoiceProfile`):localFork 下改开新 `OwnerVoiceprintPage`(同 4.2 内容 + 重录/删除入口、唤醒词当前值展示);非 localFork 维持 `SpeechProfileWidget`。

### 4.5 数据与隐私边界

- 声纹:本机 `owner.json`(向量)持久化;音频不落盘、不上传。
- 唤醒:常驻监听有显式开关(引导页 + KWS 卡片),FGS 通知可见;不把唤醒帧写入 WAL/后端;后台命中只发通知,不录音对话。
- 密钥:沿用卡片页 `provider_key:<id>` 规则,不进 JSON/HTTP 响应。

### 4.6 失败开路径

- 嵌入式后端启动失败 → 供应商页显示错误 + 重试,可跳过;引导不崩溃。
- `local-diar`/`local-kws` 模型下载失败 → 声纹页可跳过;唤醒不启动;设置里可补。
- `OnboardingSyncRuntime` 失败 → 仍完成本地引导。

## 5. 本地化

新增 key 全部经 `python3 scripts/l10n.py add`(模板/全 locale 同步)。仓库含 49 个 locale,工具要求全量:实现时对非中英 locale 先以英文/中文回退翻译补齐,`l10n.py check` 通过为准;正式文案由本地化流程覆盖。不得手改 ARB。

预计新增 key:
- 引导:本地版引导标题、供应商页「稍后设置」、声纹页标题/3 句跟读文案/录音提示/最短时长/模型下载提示/「启用语音唤醒」/完成按钮/跳过。
- 设置:唤醒词(预设、自定义、tokens 校验错误)、声纹重录/删除/已录入状态、唤醒通知标题与正文。

## 6. 测试与验证

- `test/pages/onboarding/local_onboarding_flow_test.dart`:顺序(隐私→供应商→声纹)、同意门、步骤恢复、跳过/完成 → 首页;上游流程不受影响。
- `test/.../owner_voiceprint_test.dart`:embedding 归一化+平均、`owner.json` 写入/删除、fake 录音状态机(短句拒收、重录)、模型缺失提示。
- `test/.../wake_word_listener_test.dart`:帧命中 callback、冷却、suspend 幂等、capture 会话命中不触发、启动条件矩阵(无声纹/kws 关/模型缺 均不启动)、keywords 动态生成(tokens/显示名正确)。
- `test/pages/settings/provider_cards_page_test.dart` 保持绿(重构后);新增 KWS 卡片唤醒词设置用例。
- l10n:`python3 scripts/l10n.py check`。
- 全量:`bash test.sh`(CI journeys-hermetic)。
- 手工:真机前/后台命中、FGS 通知、录音会话共存、声纹重录删除。

## 7. 风险与取舍

- **常驻监听**:耗电与商店审核(`mic` FGS 类型 + iOS 后台音频)是本期最大外部风险;已给显式开关与通知可见性,但审核结果不可控。
- **KWS 模型可达性**:`local-kws` 33 MB 走 GitHub release(无 HF 镜像),国内网络可能下载失败;失败即唤醒不可用但不阻塞其余功能。
- **自定义唤醒词**:中文需用户自填拼音 tokens,易错;tokens 校验以运行时可下载的 `tokens.txt` 为准。自动中文→拼音属后续项。
- **唤醒与录音共存的最小协调点**:选择在 CaptureController 的 2 个 start/stop 路径挂起/恢复,不引入共享状态机;若后续出现更多采集入口,需扩展协调点。

## 8. 定义完成

- 本地版新装:启动即 3 页引导,顺序正确、可恢复、可跳过。
- 声纹页可在真机录入并生成/删除 `owner.json`;唤醒开关默认开但受模型/记录约束。
- 唤醒词默认「小蜗助手」,KWS 卡片可改;设置页「声纹」可重录。
- 前台命中开聊天语音;后台命中发通知、回前台开聊天语音。
- 上游构建与 49 locale 检查全绿;相关测试全绿。