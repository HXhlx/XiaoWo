# 端侧真机实测验证计划（2026-12-01）

适用分支：`windows-zh-adapt`
修正日期：2026-12-01

## 1. 背景与目的

小蜗本地版由两个编译开关定义：`OMI_LOCAL_FORK=true` 去掉账号与上游引导，`OMI_EMBEDDED_BACKEND=true` 在本进程内启动 Dart 后端。本分支刚并入三步引导（隐私声明 → 供应商选择 → 主人声纹与唤醒词）。

2026-11-30 的真机冒烟只覆盖了本地推理链路（M1 嵌入/记忆检索、M2 本地 LLM 笔记、M3 TTS/降噪/声纹分离/标点），引导流程、声纹、唤醒词、以及数据在重启与重装下的持久化都没有在真机上验证过。Windows 桌面在本分支引入了中文适配与品牌「小蜗」。

本计划给出可复现的测试用例：常规功能、重启（进程死亡）、重装（覆盖安装保数据、清除数据全新首启）三类齐备。每个用例都写明前置条件、步骤、预期结果、证据与判定。

## 2. 测试载体

| 载体 | 标识 | 说明 |
|---|---|---|
| Android 手机 | Redmi K80 Pro，adb 序列号 `4d618bfd`（product `miro`） | USB 直连 hx-ARB33P；Android SDK 37；dev 包名 `com.friend.ios.dev` |
| Android 平板 | Xiaomi `flute`（25099RP13C），2560×1600，zh-CN | 无线 adb，地址 `adb-0db106a92022-A1kRr4._adb-tls-connect._tcp`；使用前先重连 |
| Windows 桌面 | `desktop/windows` | Electron + React；Node 22.19+，锁文件管理的 pnpm |
| macOS 桌面 | `desktop/macos` | 本次 Blocked：本机无 Mac 构建环境，且该分支 Swift 源码未做小蜗本地适配 |

Flutter SDK 位于 `D:\tools\flutter\bin\flutter.bat`，未加入 PATH，构建时显式调用或先临时加入 PATH。

## 3. 构建与安装

### 3.1 Android 本地版 APK

仓库没有脚本或 CI 设置这两个 define，必须手动传入。缺任一个都会得到上游含登录的十步引导版本，测试对象就错了。

```powershell
$env:PUB_CACHE='D:\pub_cache'; Remove-Item Env:CI -ErrorAction SilentlyContinue
cd D:\project\audio\XiaoWo\app
bash scripts/validate_mobile_build_config.sh --flavor dev --profile local_dev
flutter build apk --debug --flavor dev `
  --dart-define=OMI_LOCAL_FORK=true `
  --dart-define=OMI_EMBEDDED_BACKEND=true `
  --dart-define=OMI_APP_PROFILE=local_dev
adb -s 4d618bfd install -r build/app/outputs/flutter-apk/app-dev-debug.apk
```

使用 debug 构建而不是 profile 构建，是因为执行用例需要通过 `adb shell run-as com.friend.ios.dev` 读取应用私有目录（SharedPreferences、`owner.json`、`omi_local.db`）来验证持久化。profile/release 构建不可调试，`run-as` 不可用，只能靠界面与日志判断。如另需性能真实度，可追加 profile 构建做抽查，但不能用它验证文件级持久化。

构建完成记录 APK 的 SHA-256 与构建时间，写入证据目录。

### 3.2 Windows 桌面

```powershell
cd D:\project\audio\XiaoWo\desktop\windows
pnpm install --frozen-lockfile
pnpm build:win
pnpm typecheck; pnpm lint; pnpm test
```

若本机 pnpm 版本与 lockfile 不兼容，按仓库 `engines` 与 `pnpm-lock.yaml` 对齐版本，不要修改锁文件。

## 4. 证据规范

证据目录：`.agent-artifacts/real-device-20261201/`

命名：`<device>-<caseid>-<slug>.<ext>`，其中 `device` 取 `phone | tablet | win`，`caseid` 用下表编号，`slug` 为简短英文标识。

采集方式：

- 截图：`adb -s <serial> exec-out screencap -p > <file>.png`
- UI 层级：`adb -s <serial> shell uiautomator dump` 后 `adb pull`
- 日志：`adb -s <serial> logcat -d`（按进程或 tag 过滤后保存，不整包导出）
- 应用状态：只读取断言所需的字段（如 `onboardingCompleted`、`localOnboarding/step`、`owner.json` 的结构），不批量导出用户数据

会话结束时生成 `evidence-sha256.txt`（对证据文件逐一计算 SHA-256），并写 `summary.md` 汇总各用例结果。

UI 截图如需进入 `ui-evidence` 契约，使用 `captured_by`、`source` 字段的 `evidence.json`。

## 5. 用例

结果字段取值：`Pass`、`Fail`、`Skip`、`Blocked`。执行时填写结果、证据文件名与失败说明；失败项需给出 failure-class。

### 5.1 Android 常规功能

| ID | 用例 | 前置 | 步骤 | 预期 |
|---|---|---|---|---|
| A0 | 构建定义自检 | 已安装本地版 APK | 冷启动应用；查看首屏 | 无登录界面；启动即三步引导；内嵌后端已 booted（查日志中的后端起停行） |
| A1 | 三步引导 | 全新安装或清除数据 | 逐页完成：隐私声明 → 供应商选择 → 主人声纹 | 顺序固定；隐私页「同意并继续」写 `aiConsentGiven=true`；供应商页可「稍后设置」；声纹页可跳过；完成后进入首页；localFork 不出现权限插页 |
| A2 | 引导中断恢复 | 停在引导第 2 页 | 杀进程后重启；再杀再启 | 按 `localOnboarding/step` 恢复到对应页；已同意的隐私声明不再询问；不会假完成 |
| A3 | 主人声纹录入 | 已进入声纹页；`local-diar` 模型已下载或可下载 | 逐句跟读 3 句，每句约 5 秒以上；尝试一条过短录音；执行一次重录 | 过短录音被拒；重录可用；`<app support>/voiceprint/owner.json` 生成且字段为 `version/dim/embedding/createdAt/sampleSeconds`；原始音频不落盘 |
| A4 | 前台唤醒 | 声纹已录、`kwsEnabled=true`、`local-kws` 已下载；应用在前台 | 说默认唤醒词「小蜗助手」 | 打开聊天语音输入；冷却期内重复说不会连开 |
| A5 | 后台唤醒 | 同上；应用退到后台 | 说唤醒词；点击通知 | 发出本地通知（id 7）；点击或回到前台后打开聊天语音 |
| A6 | 录音中唤醒不触发 | 正在录音会话中 | 说唤醒词 | 不触发唤醒，不打断会话 |
| A7 | 唤醒词设置 | `local-kws` 已下载 | 在 KWS 卡片选择预设、写入自定义 tokens、尝试无效 tokens | 预设项正常；无效 tokens 拒存并提示；改词后新词生效 |
| A8 | 供应商卡片 | 首页可进入设置 | 打开供应商页；激活本地卡与云端卡；填写 key；选择主路由 | 目录加载正常；本地卡与云端卡都显示；key 保存后不出现在设置 JSON 或 HTTP 响应中 |
| A9 | 模型下载 | 供应商页 | 下载 `local-diar`、`local-kws`；中途取消一次再重试 | 进度正常；取消后重试不崩；完成后卡片显示已就绪 |
| A10 | 本地推理链路（M1/M2/M3） | 相关模型已下载 | 记忆检索；关闭云端卡后生成一条 pipeline 笔记；TTS 合成；双人对话 finalize；开启降噪后转写；SenseVoice 转写带标点 | 检索结果正常；关闭云端卡后笔记仍生成；TTS 输出 WAV；finalize 后 speaker 不只 `SPEAKER_00`；降噪改善转写；输出带标点 |
| A11 | 聊天（内嵌路径） | 已选 LLM 路由 | 发送文本，观察流式输出；选择 `local-llm` 再发一次 | SSE 流式正常；历史写入 `omi_local.db`；选本地 LLM 时本地生成；配额显示 `plan:local`，不弹付费墙 |
| A12 | 录音会话 | 麦克风可用 | 首页开始录音 → 观察实时转写 → 停止 | 生成一条对话；前台服务通知可见；撤销与 Process Now 行为正确 |
| A13 | Transcribe Later | 打开 Transcribe Later | 录制并停止 | 生成 `audio_omibatchphone_*.bin`；首页出现待处理行；Process Now 转成对话；失败时保留可重试 |
| A14 | 离线自动批次 | 飞行模式，未开 Transcribe Later | 开始录音并停止；恢复网络 | 生成 `omibatchphoneauto` 文件；联网后自动上传，只生成一条对话 |
| A15 | 权限与拒绝路径 | 卸载后全新安装 | 逐个检查录音、通知、蓝牙、位置、通讯录、相机权限；拒绝录音后再次操作 | 首页读取系统真实权限状态；拒绝录音不崩溃，界面可用，设置中可重新授权 |
| A16 | 设置全组可达 | 首页可进入设置 | 遍历 Device / Recording & Transcription / Notifications & Display / Privacy & Data / Help & About 各分组 | 每个可见项能打开对应页；localFork 隐藏项（profile、plan/usage、upgrade、referral、integrations、signOut、deleteAccount）不可见且搜索不到 |
| A17 | 对话/记忆/任务 | 已有若干数据 | 浏览对话列表与详情、删除确认；检索记忆；查看任务 Today/Tomorrow/Later；检查采集后是否自动生成任务 | 删除需确认；记忆检索返回可读条目，不显示裸向量；任务分组完整；采集不会自动创建任务 |

### 5.2 重启用例（进程死亡，数据必须保留）

重启用例的关键是：杀进程或重启后，本地数据不丢失、不重复、不误判。

| ID | 场景 | 步骤 | 预期 |
|---|---|---|---|
| R1 | 引导中断 | 在引导第 1 页或第 2 页 `am force-stop` 后重启 | `localOnboarding/step` 与 `aiConsentGiven` 保留；不重问同意；不出现假完成 |
| R2 | 声纹保存后杀进程 | 声纹页完成后立即 `am force-stop`，再启动 | `owner.json` 与 `ownerVoiceprintRecorded` 完整；引导完成状态正确；唤醒按条件启动 |
| R3 | 模型下载中杀进程 | 下载进行中杀进程，再启动 | 未完成的模型不会被当就绪；卡片状态正确；重试或下载队列可恢复 |
| R4 | 唤醒开启时杀进程 | `kwsEnabled=true` 时 `am force-stop`，再启动 | 监听重新启动；不重复引导；不重复通知。进程死亡时未消费的后台唤醒标记丢失属预期行为，需记录 |
| R5 | 实时录音中杀进程 | 录音过程中杀进程，再启动 | 安全副本 WAL 恢复并上传；不产生重复对话；首页状态一致 |
| R6 | Transcribe Later 录制中/停止后杀进程 | 两种情况分别杀进程再启动 | 批次文件与账本恢复；首页待处理行重现；Process Now 可用 |
| R7 | 离线自动批次待上传时杀进程 | `omibatchphoneauto` 生成后杀进程；先离线启动，再联网 | 自动上传，绑定原会话，不重复 |
| R8 | 端侧转写或 from-segments 上传中杀进程 | 转写或上传过程中杀进程 | 恢复后不产生重复对话；上传失败的保留原始音频 |
| R9 | 系统重启 | 重启设备后启动应用 | 三步引导不重复；设置、声纹、模型、对话、记忆、任务全部保留；内嵌后端 booted |
| R10 | 重启后权限被撤销 | 在系统设置中撤销麦克风、蓝牙、通知权限，再启动应用 | 界面反映真实状态；录音时重新请求麦克风；唤醒在缺权限时静默失败，不崩溃 |

### 5.3 重装用例

**风险提示**：重装用例会永久删除该设备上的本地数据，包括 `omi_local.db`、WAL 与录音、模型文件、声纹、供应商密钥。执行前必须确认设备是测试设备且数据可弃。先跑完 R 系列并导出证据，再执行本节。不得用重装或清数据作为其他问题的修复手段。

| ID | 场景 | 步骤 | 预期 |
|---|---|---|---|
| RI1 | 覆盖安装（升级语义） | 在已有数据的设备上 `adb install -r` 覆盖安装 | `onboardingCompleted`、`owner.json`、模型文件、供应商设置与密钥、对话、记忆、任务全部保留；不重走引导；唤醒仍可用 |
| RI2 | 同版本或降级覆盖重装 | 重复 RI1 的操作，或安装同版本 APK | 设置不重置；数据库不重建；不产生重复对话 |
| RI3 | 清除数据后全新首启 | `adb shell pm clear com.friend.ios.dev` 后启动 | 回到三步引导第 1 页；`aiConsentGiven`、声纹、模型、密钥、对话、记忆、任务全部为空；身份 `local-dev-user` 重新建立；权限重新请求 |
| RI4 | 卸载后全新安装 | `adb uninstall` 后重新安装并启动 | 与 RI3 一致；本地数据全部丢失，这是预期行为 |
| RI5 | 导出后再重装 | 如有导出/备份能力，先导出，重装后尝试读回 | 导出文件可读回；重装不清除应用外部保留的导出 |

### 5.4 Windows 桌面

| ID | 用例 | 步骤 | 预期 |
|---|---|---|---|
| W1 | 构建与启动 | `pnpm build:win` 后启动应用 | 构建成功；应用启动无白屏；localFork 隐藏 Agents、Plan & Usage、连接器 Hub |
| W2 | 中文界面 | 遍历导航、设置十个标签页、引导、聊天、按住说话 | 界面与文案为中文；品牌显示「小蜗」；设置 `VITE_OMI_UI_LOCALE=en` 后回切英文 |
| W3 | 引导恢复 | 引导中途退出重启 | `onboardingStep` 恢复；完成状态保留 |
| W4 | 会话同步 outbox | 离线停止一次录制，重启后联网 | outbox 行持久化；重启后重试上传；状态机 `pending → posting → done`，不重复 POST |
| W5 | 数据库恢复 | 正常重启，以及模拟数据库损坏后重启 | 出现数据库恢复提示；数据不丢失 |
| W6 | e2e 套件 | 运行 `pnpm test:e2e:lifecycle`、`:cold-start`、`:db-recovery`、`:conv-sync`、`:ptt` | 全部通过；输出保存到证据目录 |
| W7 | 重启 | 录制或对话进行中退出应用，再启动 | outbox 恢复；窗口与托盘状态正确 |
| W8 | 重装 | 卸载后重装；以及覆盖安装 | 卸载重装清除 `userData`，引导从第 1 步开始；覆盖安装保留 `appSettings`、`localStorage` 与数据库 |

Windows 端没有 BLE 与 WAL，麦克风通道断线重连与录制中崩溃是已知缺口，用例如实记录，不做掩盖。

### 5.5 macOS 桌面（Blocked）

本次不执行，原因：本机无 Mac 构建环境；本分支 macOS Swift 源码未做小蜗本地适配，仍是上游远端客户端。

保留以下用例，待有环境时执行：

- 退出后重新打开：新进程属于同一个 bundle，`isSignedIn` 与 `hasCompletedOnboarding` 保留，端口重新绑定（`desktop/macos/e2e/SKILL.md` §2i PERM-06）。
- `desktop-update-relaunch.yaml`：重启后 About 显示目标 build。
- capture-source-recovery：重启后恢复采集意图。

## 6. 失败分类

用例失败时按 `product/failure-classes.md` 的规则选择 `FC-<slug>` 失败类，并记录家族。失败类由作者判断，不按文件路径自动推导。若用例触发了 fallback/降级分支，需断言对应遥测 outcome（recovered / degraded / exhausted）。

## 7. 执行顺序

1. Windows：安装依赖并构建，运行 W1–W6。
2. Android 手机：构建并安装 → A0–A17 → R1–R10 → 导出证据 → RI1/RI2（覆盖安装）→ RI3/RI4（清数据或卸载，最后执行）。
3. Android 平板：先重连无线 adb，跑同一套用例；与硬件相关的项按平板能力标 Skip。
4. macOS：落档并标 Blocked。
5. 生成 `summary.md`、`evidence-sha256.txt`，把本计划的正式结果更新回仓库。

## 8. 收尾

- 回归：`cd app && bash test.sh`，然后 `make preflight`。
- 可选的真机性能测试，须遵守 never-uninstall 规则：`bash app/tool/perf_device_run.sh --platform android --device 4d618bfd --accept-baseline`。
- 失败项写入记录，不掩盖、不跳过。

## 9. 风险

- 内嵌后端启动失败时是 fail-open，会回退到配置的远端地址。A0 必须显式确认走的是内嵌路径，否则后续用例测错后端。
- 平板无线 adb 可能随时掉线，每个用例前用 `adb devices -l` 复核连接。
- `pm clear` 与卸载不可逆，C 系列用例放在最后，执行前先确认设备是测试设备。
- Windows 本机 pnpm 版本可能与 lockfile 冲突，按仓库约束对齐，不擅自改锁文件。

## 10. 执行结果（2026-12-01）

执行设备：

| 设备 | 型号 | 系统 | 连接 | 备注 |
|---|---|---|---|---|
| phone | Redmi K80 Pro (`4d618bfd`) | Android SDK 37 | USB | 执行中途断开，后续用例转移到 phone2 |
| phone2 | Redmi K40 (`192.168.31.149:5555`) | Android 13 / SDK 33 | 无线 adb | 输出目录仍用 `phone2-` 前缀 |
| tablet | REDMI Pad 2 Pro (`flute`) | Android 16 | 无线 adb | 2560×1600，zh-CN |
| win | hx-ARB33P | Windows 11 | 本机 | — |

构建产物：`app-dev-debug-local.apk`，SHA-256 `d14c1ce4e988ed1e4a25b40b47f6336ce5c5426da418b7e5807af4edf4a86013`，构建参数含 `OMI_LOCAL_FORK=true` 与 `OMI_EMBEDDED_BACKEND=true`。

### 10.1 结果汇总

| ID | 结果 | 证据 | 说明 |
|---|---|---|---|
| A0 | Pass | `phone-A0-boot-logcat.txt`、`phone2-R4-relaunch-logcat.txt`、`tablet-A0-boot-logcat.txt` | 三台设备均确认 `embedded local backend at http://127.0.0.1:<port>/`，走内嵌后端 |
| A1 | Pass | `phone2-RI4-fresh-first-launch.png`、`phone2-A1-step2-provider.png`、`phone2-A1-step3-voiceprint.png`、`phone2-A1-skip-done-home.png` | 全新安装即三步引导；同意写 `aiConsentGiven=true`；供应商页可跳过；完成进首页；localFork 无权限插页 |
| A2 / R1 | Pass | `phone2-R1-resume-after-kill.png`、`tablet-R1-after-kill.png` | 第 2 页杀进程重启后回到第 2 页，同意不重问，无假完成 |
| A3 | Blocked（需真人发声） | `phone2-A1-step3-voiceprint.png`、`phone2-A3-diar-ready.png`、`phone2-A3-diar-download-30s.png` | 声纹页、3 句提示、模型自动下载（0%→59%→完成）均正常；录入 3 句需真人对着麦克风说话，adb 无法注入 |
| A4 / A5 / A6 | Blocked（依赖 A3） | — | 唤醒需要先录声纹 |
| A7 | Skip | `phone2-RI1-baseline-launch.png` | KWS 卡片可见，预设/自定义 tokens 校验未展开 |
| A8 | Partial | `phone2-A1-step2-provider.png`、`phone2-RI1-baseline-launch.png` | 目录加载、本地/云端卡显示、激活态可见；key 输入未测 |
| A9 | Pass | `phone2-A9-download-progress1.png`、`phone2-A3-diar-download-30s.png`、`phone2-R3-after-download-kill.png` | 下载进度正常；下载中杀进程后无半成品文件被当就绪；重启可重试 |
| A10 | Not run | — | 需完整模型 + 激活 LLM/diar，本次未配置 |
| A11 | **Fail** | `phone2-A11-chat-reply.png`、`phone2-A11-chat-error-logcat.txt` | 发送 `hello`，用户消息落库，随后返回「我们这边出了点问题。请重试。」；后端 `/v1/provider/active` 的 `llm:[]`，无语言模型路由；日志 `mobile_chat_failure class=server stage=stream status=null` |
| A12 | Partial | `phone2-A12-recording-live.png` | 录音会话启动，`聆听` 状态与前台服务通知可见；本次输入为静音，未产出转写 |
| A13 / A14 | Not run | — | 需真实语音与待转写录制 |
| A15 | Pass | `phone2-A15-mic-permission-dialog.png`、`phone2-A15-after-deny.png` | 拒绝麦克风后不崩溃、界面可用；提示为泛化「出错了！请稍后再试。」 |
| A16 | Pass | `phone2-A16-settings.png`、`tablet-A16-settings.png` | 五个分组齐全；localFork 隐藏项均不可见 |
| A17 | Pass | `phone2-A17-tasks.png` | 任务页空态文案正确 |
| R2 | Blocked | — | 依赖 A3 声纹录入 |
| R3 | Pass | `phone2-R3-after-download-kill.png` | 下载中杀进程后未就绪模型不被误认，回到第 2 页 |
| R4 | Pass | `phone2-R4-kill-relaunch-home.png`、`tablet-R4-relaunch.png` | 杀进程重启直达首页，不重走引导，内嵌后端重新 booted |
| R5 | Pass（静音输入） | `phone2-R5-recording-8s.png`、`phone2-R5-wals-relaunch.json`、`phone2-R5-local-segment.json` | WAL 24 分片全部 `synced`、单 session、无重复；静音无转写，对话数 0；音频文件保留 |
| R6 / R7 / R8 | Not run | — | 需 Transcribe Later / 自动批次 / from-segments 数据 |
| R9 | Skipped | — | 无线 adb 设备重启后可能失联，未做整机重启 |
| R10 | Pass | `phone2-R10-mic-revoke-dialog.png` | 撤销麦克风后重启应用正常，录音时重新弹权限请求 |
| RI1 | Pass（K80、平板）/ Skip（K40） | `phone-RI1-after-overwrite.png`、`phone-RI1-prefs-after.xml`、`tablet-RI1-prefs-after.txt` | K80 覆盖后 `uid/aiConsentGiven/localOnboarding/step` 保留；平板覆盖后 `onboardingCompleted`、模型文件保留。K40 因旧包签名不同无法覆盖（`INSTALL_FAILED_UPDATE_INCOMPATIBLE`） |
| RI2 | Skip | — | 覆盖安装仅执行一次，未做同版本重复覆盖 |
| RI3 | Pass | `tablet-RI3-fresh-first-launch.png` | `pm clear` 后回到三步引导首启，`uid` 重建，旧状态清空 |
| RI4 | Pass | `phone2-RI4-fresh-first-launch.png` | 卸载后全新安装，三步引导首启 |
| RI5 | Not run | — | 导出/备份能力未涉及 |
| W1 | **Fail** | 构建日志 | `pnpm build:win` 在 afterPack 阶段失败：`[fix-pimono-chalk-unpack] FAIL: no nested chalk at ...\pi-coding-agent\node_modules\chalk`；`pnpm typecheck` 通过；`eslint` 29 个错误全部位于未改动的 `note-shared/*.mjs`（存量） |
| W2–W8 | Blocked | — | 依赖 W1 产出 |
| macOS | Blocked | — | 无 Mac 环境；本分支 macOS 源码无小蜗适配 |

### 10.2 缺陷与发现

1. **聊天无 LLM 路由时只报通用错误**（A11）：`/v2/messages` 返回 200 后流中断，界面显示「我们这边出了点问题。请重试。」，未提示用户去供应商页激活语言模型。用户无法从错误信息判断原因。
2. **本地版隐私声明文案仍指向服务器与第三方服务**（A1）：正文写「安全存储在服务器」「由 Deepgram 和 OpenAI 处理」，与 `OMI_LOCAL_FORK` 的纯本地定位不符。
3. **Android 权限弹窗应用名为「Omi Dev」**（A15）：本地版未改应用显示名，桌面端已用「小蜗」。
4. **Android 15+ 提示 16 KB 页对齐失败**（K80，Android SDK 37）：`libwhisper.so`、`libllama.so`、`libggml*.so`、`libsherpa-onnx*.so`、`libonnxruntime*.so` 等多个原生库未按 16 KB 对齐；Android 16 起 Google Play 强制该要求，发布前需处理。debug 构建必现，release 构建需另行确认。
5. **K40 旧包签名与新构建不一致**（RI1 Skip）：覆盖安装被系统拒绝，只能卸载重装；测试记录中需注明设备来源构建。

### 10.3 未完成项

- 声纹录入、前台/后台唤醒、录音中不触发（A3–A6、R2）：需真人说话，建议由设备持有人执行。
- Transcribe Later、离线自动批次、端侧转写恢复（A13、A14、R6–R8）：需真实语音与网络切换。
- M1/M2/M3 本地推理（A10）：需先激活 LLM 并下载 diar/TTS/KWS 全套模型。
- Windows 打包（W1）与后续 W2–W8：打包脚本在 pnpm 10 hoisted 布局下失败，需修复 `fix-pimono-chalk-unpack.mjs` 或其依赖树假设。
- 整机重启（R9）：无线 adb 设备重启后失联风险，改用 USB 设备时补测。

### 10.4 回归与静态检查（本机）

| 项 | 结果 | 说明 |
|---|---|---|
| `bash test.sh` | Blocked（Windows） | 在 `app/tool/test_perf_gate.py` 阶段中断：`ModuleNotFoundError: No module named 'fcntl'`。`device_run.py` 顶层 `import fcntl` 是 POSIX-only，Windows 无法整跑该脚本。属既有平台限制，非本次改动引入。 |
| 本地引导单测 | Pass | `flutter test test/pages/onboarding/local_fork_onboarding_flow_test.dart test/pages/onboarding/owner_voiceprint_step_test.dart test/pages/onboarding/local_fork_connect_test.dart`，4 个用例全部通过。 |
| `scripts/pr-preflight --lane local` | 通过（退出码 0） | 选择并列出相关检查；未发现失败。 |
| `make preflight` | 未执行 | 本机 Git Bash 无 `make`；改用上面的 `pr_preflight.py --lane local` 等价路径。 |
| Windows `pnpm typecheck` | Pass | 退出码 0。 |
| Windows `pnpm lint` | Fail（存量） | 29 个 error 全部位于未改动的 `note-shared/note-citations.mjs`、`note-sources.mjs`（`explicit-function-return-type`、`no-control-regex` 等），与本次测试改动无关。 |
