# 小蜗第一阶段测试更新计划（2026-12-07）

适用分支：`test/phase1-refresh`（起点 `origin/xiaowo-main` @ `580981c1d5`）
上游对比基准：`7a93090c0d`（2026-12-03 最后一次同步进来的上游提交）
执行：hx-ARB33P 上的 Claude Code 与 opencode（模型 deepseek-flash）。规划与监控在远端，不直接跑测试。

## 1. 依据

- 第一阶段定位：战略文档「第一阶段修订（2026-12-03）」，`docs/launch/2026-12-03-phase1-video-plan.md` 开头十条。
- 与上游的差异：`REBRAND-TODO.md`「代码目录去留（已决）」，`AGENTS.md`（本 fork 不带服务端），`app/lib/env/local_fork.dart`，`app/lib/local_backend/embedded_backend.dart`。
- 前几轮真机记录：`docs/test-plans/2026-12-01-on-device-real-device.md`、`2026-12-05-phone-batch-mic.md`（缺陷 F1–F8）。

## 2. 定位 → 测试怎么变

| 定位 / 差异 | 测试怎么变 |
|---|---|
| 只支持安卓手机 | 本轮只跑 Android 相关：Flutter 单测、Android JVM 单测、端侧后端测试、两台真机。iOS、macOS、Windows 测试保留不动，不跑。 |
| 去账号（`OMI_LOCAL_FORK=true`） | 新增「小蜗通道」：用发布用的 define 跑全量 Flutter 单测，减去排除清单。登录、订阅、推荐等上游用例只留在默认通道。 |
| 后端端侧化；已删 Python 后端、web、插件、SDK、固件 | `tools/flutter_backend` 测试纳入必跑。已删目录里残留的测试文件删除，并清理指向它们的引用。 |
| `backend-go/`（上游同步带进来的 Go 服务） | 不在已决删除清单里。本轮不跑、不删，列为待决 → **已决定（2026-12-08）**：机主决定去掉，已整目录删除。 |
| 模型本地化、供应商国产化 | 端侧 STT/TTS/LLM 路由测试纳入必跑；真机核对本地模型路径。 |
| 品牌 omi → 小蜗 | 修正还在断言旧品牌文案的用例；新增品牌守卫：中英 ARB 的用户可见文案不含 "Omi"（白名单除外）。 |
| 后台为主，前台是总管 | 真机：后台、熄屏持续记录；聊天能答「刚才说了什么」「要我做什么」，慢可以接受。 |
| 没有实时字幕 | 真机：录音时不出现逐字实时转写，对话在处理后出现。不新增实时字幕用例。 |
| 没听清，再听一遍 | 端侧后端：原声留存与回放接线的用例；真机：手机麦克风会话能否回放。代码看批次通路不写原声，预期在这里暴露缺口。 |
| 视觉冻结 | 新增「默认关闭」断言；视觉用例保留不扩展；真机不测视觉。 |
| 体验优化移到第二阶段 | 不新增体验与性能门禁；`perf_gate` 保留，不作第一阶段门槛。 |
| 人工耳蜗颈环 | 没有专用代码和硬件，本轮不覆盖，记入未覆盖项。 |

## 3. 测试通道

| 通道 | 命令 | 本轮 |
|---|---|---|
| L1 默认通道 | `cd app && bash test.sh --concurrency=4` | 必跑：基线 + 修改后 |
| L2 小蜗通道 | `flutter test --concurrency=4 --dart-define=OMI_LOCAL_FORK=true --dart-define=OMI_EMBEDDED_BACKEND=true`（全量减排除清单；A1 验证能否再加 `OMI_APP_PROFILE=local_dev`） | 新增，必跑 |
| L3 Android JVM | `cd app/android && ./gradlew :app:testDevDebugUnitTest --max-workers=4` | 必跑 |
| L4 端侧后端 | `cd tools/flutter_backend && dart test`（依赖 Flutter 时用 `flutter test`） | 必跑 |
| L5 仓库工具 | `python3 -m pytest .github/scripts scripts` | 必跑；保证 preflight 可用 |
| L6 静态 | `cd app && flutter analyze`；`python3 scripts/l10n.py check` | 必跑 |
| 真机 | adb 脚本驱动，见第 6 节 | 必跑，两台 |
| 不跑 | `desktop/**`、`app/ios`、`app/integration_test`、`app/e2e`、`app/.maestro`、`backend-go/**` | 保留不动 |

Flutter 由 mise 管理，本轮用 3.47.9（Dart 3.13.7），机主自己构建 APK 用的也是它。

| 版本 | Dart | 能解 lock | 能编安卓 |
|---|---|---|---|
| 3.44.5（仓库钉的） | 3.12.2 | 否（lock 要 ≥3.13） | 是 |
| 3.47.9 | 3.13.7 | 是 | 是 |
| 3.50.2（mise 默认） | 3.14.2 | 是 | 否（要 Gradle ≥9.3.1、AGP 9；仓库是 8.14.2、8.11.1） |

mise 已把 3.47.9 排进删除队列（2026-12-08 15:20），但被跟踪的配置还在用的版本不会删；`~/xw-test-refresh/mise.toml` 选了 3.47.9。
机主已决定改仓库钉的版本：V 阶段在本地分支 `chore/flutter-3.47.9` 上改好（并在仓库根目录加 `mise.toml` 选 3.47.9）。fork 的 pre-push 钩子在未改动的 `origin/xiaowo-main` 上就是红的，单独推送被拦下；A3 修好那几项测试后，Z 把这个分支合进本分支，一起开一个 PR。在那之前本分支用 `xw-commit` 提交（先用 3.47.9 的 `dart format --line-length 120` 格式化暂存的 `app/` Dart 文件，再用钩子自带的 `OMI_SKIP_DART_FORMAT=1`）；合入后，Z 先把 `origin/xiaowo-main` 合进本分支。

本 fork 没有 `origin/main`，preflight 用 `python3 .github/scripts/pr_preflight.py --lane local --base origin/xiaowo-main`。

## 4. 分类规则（A2 打标，A3 按标执行）

每个失败或加载失败的测试文件，以及已删目录里的每个测试文件，打且只打一个标。同一根因的文件可以成组打标，但要给出根因和完整文件列表。

| 标 | 判定 | 处理 |
|---|---|---|
| KEEP | 应跑的通道都通过 | 不动 |
| FIX-BRAND | 只因 omi→小蜗 改名（文案、应用名、资源名）而失败 | 把期望值改成当前 l10n / 资源里的新值 |
| FIX-FORK | fork 有意改了行为，能指出提交或文档写明意图 | 按新行为改测试，提交信息引用该提交 |
| UPSTREAM-ONLY | 断言上游才有的行为（登录、订阅、推荐、云端账号等），只在 L2 失败 | 不改文件；写进 L2 排除清单并注明原因 |
| DELETE-REMOVED | 被测代码已被 fork 删除且无替代；或文件位于已删目录（`backend/`、`web/`、`plugins/`、`sdks/`、`omi/firmware/`） | 删除；同步清理引用（failure-classes、invariants、checks-manifest、CI） |
| DEFECT | 测试暴露产品缺陷（与产品文档或 fork 意图不符） | 不改测试；记缺陷编号；L2 写入「已知红」清单 |
| ENV | 环境原因（时区、语言、原生库、网络、Flutter 版本） | 能在测试脚手架里小改就改，否则记录 |
| OUT-OF-SCOPE | 桌面、iOS、视觉、挂坠硬件 | 不跑、不动 |

拿不准时标 DEFECT 或 ENV 并写明理由，不要猜成 FIX。不得为了变绿放宽断言、删断言或加 skip。

## 5. 新增用例（A4）

只加第一阶段必需、保持封闭（无网络、无真机）的小用例：

1. 视觉冻结：全新偏好下 `chestCameraEnabled` 为 false。
2. 品牌守卫：`app_zh.arb`、`app_en.arb` 的用户可见值不含独立的 "Omi"（技术用法按键名白名单豁免，现存待改名文案单独登记）；dev / prod 的 `app_name` 为「小蜗 Dev」「小蜗助手」。
3. 端侧后端原声留存：超过 30 天的 `conversation_audio` 被清理，未超过的保留，留存会话的 `audio_files` 非空。已有用例覆盖就不重复写。
4. 小蜗通道运行器 `app/tool/test_fork_lane.sh`：读 `app/test/fork_lane_exclude.txt`（UPSTREAM-ONLY）与 `app/test/fork_lane_known_red.txt`（DEFECT）；清单外的失败让脚本失败。不改 `test.sh`，减少与上游同步的冲突。
5. 真机脚本入库：B1 用到的脚本整理进 `app/tool/real_device/phase1/`，不含序列号。

## 6. 真机验证（B1）

| 载体 | 标识 | 说明 |
|---|---|---|
| phone（Redmi K40） | `${PHONE_USB_SERIAL}` | Android 13，USB 接 hx-ARB33P |
| tablet（REDMI Pad 2 Pro） | `${TABLET_USB_SERIAL}` | Android 16，USB 接 hx-ARB33P |

构建：在 `wt-device` 里 `flutter build apk --debug --flavor dev`，define 与 `app/.vscode/launch.json` 一致（`OMI_APP_PROFILE=local_dev`、`OMI_EMBEDDED_BACKEND=true`、`OMI_LOCAL_FORK=true`、`OMI_API_BASE_URL=http://127.0.0.1:8100/`），另加 `OMI_GIT_SHA`、`OMI_GIT_DIRTY=false`、`OMI_BUILD_NUMBER=local`。只用 `adb install -r` 覆盖安装，保留数据。

用例（全部不清数据）：

| ID | 用例 | 预期 |
|---|---|---|
| D0 | 构建自检 | 冷启动无登录；logcat 有 `embedded local backend at http://127.0.0.1:<port>/` |
| D1 | 品牌与中文 | 启动器、权限弹窗、前台服务通知显示「小蜗」；主要页面的 uiautomator 文本无 "Omi"（F1、F2 回归） |
| D2 | 设置隐藏项 | 账号、套餐用量、升级、推荐、集成、退出、删号不可见，搜索也搜不到 |
| D3 | 手机麦克风录音 → 对话 | 开关可开；前台服务在；WAL 落盘；上传 202 → completed；对话出现，转写正确；首页不卡在「正在转录」（F6 回归） |
| D4 | 没有实时字幕 | 录音期间页面不出现逐字转写；处理后对话才出现 |
| D5 | 再听一遍 | 打开 D3 的对话详情，看能否播放原声；同时用后端接口看 `audio_files`、`conversation_audio` |
| D6 | 总管问答 | 已有 LLM 路由时，问「刚才说了什么」「要我做什么」，记录答复与耗时；没有路由记 Blocked，不填密钥 |
| D7 | 后台熄屏 | HOME + 熄屏 2 分钟以上仍在录，WAL 持续增长 |
| D8 | 上传期间不丢音（F7 回归） | 连续 3 分钟以上，上传时段没有缺口 |
| D9 | 静音不造会话（F3 回归） | 静音 2 分钟不产生新对话 |
| D10 | 重启自恢复 | `am force-stop` 后启动，录音意图恢复，不重复对话 |
| D11 | 覆盖安装保数据 | `install -r` 后对话、设置、模型保留，不重走引导 |
| D12 | 视觉冻结 | 胸前相机开关默认关；录音时没有相机前台服务 |

平板跑 D0–D5、D10–D12。外放→麦克风前先查有没有别人的 scrcpy 占着音频路由；有就记 Blocked，不杀进程。

语音素材：优先用设备上已有的测试录音；没有就用 `~/tools/espeak/usr/bin/espeak-ng -v cmn` 合成 16 kHz 单声道中文 WAV。

证据：`~/xw-test-refresh/evidence/real-device-20261207/`，命名 `<device>-<case>-<slug>.<ext>`，结束时生成 `evidence-sha256.txt`。

需要机主同意才做（本轮不做）：清数据或卸载后的全新首启、整机重启、撤销系统权限、填写云端密钥。

## 7. 阶段与关卡

| 阶段 | 执行者 | 内容 | 关卡 |
|---|---|---|---|
| P0 | Claude Code | 核对 mise 的 Flutter，建两个工作树，装依赖，记设备基线 | — |
| V | Claude Code | 仓库钉的 Flutter 改为 3.47.9，加 `mise.toml`（本地分支，未推送；由 Z 合进本分支） | — |
| F | Claude Code | 修 R-01（WAL 解码 worker 没初始化 opus），先写会红的回归测试（本地分支 `fix/sync-opus-worker`，由 Z 合进本分支） | — |
| B2 | opencode | F 之后真机复测 B1 里因 R-01 失败或测不了的用例 | 机主已允许用小蜗签名编复测包 |
| G | Claude Code | 理顺 `config/feature-flags.yaml`：14 个既在用又退役的 flag，按代码读不读决定去留，不改运行行为（本地分支 `fix/flag-registry-dedup`，由 Z 合进本分支） | — |
| A1 | Claude Code | 基线：L1–L6 全跑，只记录不改 | — |
| A2 | Claude Code | 按第 4 节打标，出分类表 | **规划者审核后才进 A3** |
| A3 | Claude Code | 按标修改、删除，分类提交，复跑 | — |
| A4 | Claude Code | 第 5 节新增用例与小蜗通道 | — |
| B1 | opencode | 第 6 节真机验证（与 A1–A4 并行） | — |
| Z | Claude Code | 结果写回本文件，推分支、开 PR（不合并） | **规划者审核后才推送** |

## 8. 安全

- 两台手机：禁止卸载、清数据、重启、`flutter run/install/drive`。PATH 上的 `adb` 和 `flutter` 是守护脚本。规划者每轮比对 `firstInstallTime` 与应用数据目录 inode，变了立即叫停。
- 不改产品代码；不碰 `~/project/audio/XiaoWo` 主工作树（Syncthing 共享，另有会话在用）。
- 不读、不写、不打印任何密钥。

## 9. 待决（不阻塞本轮）

1. 原声保留天数 → **已决定（2026-12-08）**：机主定为默认 7 天、可在设置里改、最长 30 天。一个用户设置（`localAudioRetentionDays`）同时决定手机上的原声和端侧后端存的原声；设置页给 1、3、7、14、30 天几档；去掉「始终保留」与「自动删除已同步副本 N 天」，两者合入这一个设置；之前选了「始终保留」的安装升级后按 30 天处理。原声保留的 2 GB 上限与「没上传、没确认的音频不删」保持不变。
2. 手机麦克风批次通路（`POST /v2/sync-local-files`）不写 `conversation_audio`，手机单机会话可能无法「再听一遍」。D5 给出真机结论。
3. `backend-go/`、`backend/` 里的非测试残留代码及 `backend-go-checks.yml` 是否整体删除 → **已决定（2026-12-08）**：去掉 backend-go，整目录连同只为它服务的 workflow、测试脚本、ci-budget 与 AGENTS.md 预算条目一并删除；`backend/` 残留此前已由 H 删除。
4. fork 的 GitHub 移动端检查全红（PR #9 七项失败），本轮不修 CI。
5. （2026-12-07 已决）Flutter 版本冲突：仓库钩子和 CI 钉 3.44.5（Dart 3.12.2），fork 的 `pubspec.lock` 要 Dart ≥3.13；mise 默认的 3.50.2 编不了安卓。改为钉 3.47.9，随本 PR 合入。
6. mise 默认是 3.50.2，编不了本仓库的安卓。仓库根目录的 `mise.toml` 合入后，在仓库里会自动用 3.47.9。
7. （2026-12-07 已决）R-01：手机录音上传后，后端在 worker isolate 里解码时 opus 没初始化，对话生成不了。机主决定修，随本 PR 合入（F 阶段）。
8. fork 的 pre-push 钩子本来就红（全局 hooksPath 干扰临时仓库、测试读已删的 `backend/Dockerfile`、依赖被改写掉的上游提交）。由 A3 修，修好前任何推送都会被拦。

## 10. 结果

> 执行 2026-12-07 至 2026-12-08，两条真机：phone（Redmi K40，`${PHONE_USB_SERIAL}`，Android 13）、tablet（REDMI Pad 2 Pro，`${TABLET_USB_SERIAL}`，Android 16）。Flutter 3.47.9 / Dart 3.13.7。下列平台序列号一律用占位符；证据目录 `runs/`、`evidence/` 见各阶段报告。

### 10.1 通道前后对比

分类计数来自 A2：387 条，KEEP 0 / FIX-BRAND 7 / FIX-FORK 0 / UPSTREAM-ONLY 36 / DELETE-REMOVED 329 / DEFECT 0 / ENV 15 / OUT-OF-SCOPE 0。A1 是基线（未改），A3 是修改后，A4 新增用例，H 删除后端残留与修 pre-push。

| 通道 | A1 基线 | 修改后（A3/A4/H 合入、删除后端后） | 变化 |
|---|---|---|---|
| L1 默认（Dart） | exit 1；11954 例，11927 过 / **17 败** / 10 skip；8 个失败文件 | exit 1；11944 过 / **4 败** / 10 skip；仅 `objectbox_vector_index_test.dart`（ENV，本机缺 `libobjectbox.so`，登记为 known-red） | 17→4，全部 ENV known-red |
| L2 小蜗通道 | exit 1；11680 过 / **264 败** / 10 skip；48 文件 | `bash app/tool/test_fork_lane.sh`（A4 运行器）exit 0；11227 过 / 10 skip / **4 败**（全 objectbox known-red） | 264→4，全部 ENV known-red |
| L3 Android JVM | exit 0；198 过 | exit 0；198 过 | 持平 |
| L4 端侧后端 | exit 0；203 过 | exit 0；**205 过**（A4 新增 2 条留存用例；F 的回归测试亦在内） | +2 |
| L5 仓库工具 | exit 1；1583 过 / **394 败**（336 为 go_port 子用例）+ 16 收集错误 | exit 1；1584 过 / **336 败**（go_port，OUT-OF-SCOPE）+ 8 skip + 8 收集错误（spine）；A3 的 58 个真实失败清零；H 再删 `test_every_mapped_python_path_exists` 后 go_port 336 亦清零 | 58 真实失败 →0；go_port 由 336 →0（H 删测试） |
| L6 静态 | `flutter analyze` 0 error / 92 info；l10n pass | `flutter analyze --no-fatal-infos --no-fatal-warnings` 0 error / 15 warning / 77 info（92 issues，均非 fatal）；`python3 app/scripts/l10n.py check` 49 locales / 4907 keys pass | 持平 |

L5 的 16→8 收集错误是 A3 删除后端残留测试的直接结果；剩余 8 个 `scripts/dev-harness/tests/spine` 是 `contracts/spine/files.json` 的 append-only 注册条目（`dev_harness` 包随后端删除而报 `ModuleNotFoundError`），与基线一致，未强删以免新增 `protected file missing`，列为待决（需独立 spine lifecycle PR）。

**Z 阶段最终复跑（合入全部改动后）**：L1 exit 1（仅 objectbox known-red）、`bash app/tool/test_fork_lane.sh` exit 0（仅 objectbox known-red）、L3 `BUILD SUCCESSFUL`、L4 206 过、L5 1610 过 / 8 skip / 8 spine 收集错误、L6 analyze 0 error / 15 warning / 77 info + l10n 49/4907 pass。此处复跑还暴露并修复了一个 A3/H 遗漏的引用：`app/test/unit/local_currency_price_test.dart` 的一个子测试读 H 随后端删除的 `backend/config/checkout_currency_format.json`（H 只跑了 L5，没跑 app Dart 测试，故漏网）；按 DELETE-REMOVED 删掉该子测试，保留另外两个自足断言与 region 测试（`b4c2b591dd`）。

### 10.2 删除与修改计数

- **删除（A3 `a574456f60`）**：598 个测试/夹具文件，621 文件改动、179652 行删除。按顶层目录：`backend` 574（`backend/tests/unit` 260、`backend/tests/integration` 22、`backend/testing/**` 多为 pipeline_lab 分组、`backend/scripts` 7 等）、`web` 11、`.github/scripts` 7、`omi` 3、`plugins` 2、`sdks` 1。
- **删除（H `d6e2836e22`）**：上游同步带回的 Python 后端残留 540 个 tracked 文件（含 `backend/config/checkout_currency_format.json` 与生成脚本，`backend-go/` 298 个文件零改动，见待决）。
- **删除（H `d2b3a3e167` / A3 `a574456f60`）**：go-port 存在性测试 `test_every_mapped_python_path_exists`（断言 336 条已删 `backend/**` 路径存在）。
- **修改（A3 `da60f3e280`）**：7 个 FIX-BRAND 文件（说话人标签、短信 URI、挂坠默认名、`Get Omi Device Clicked` wire name、两处 UTF-8 夹具头）。
- **修改（A3 `2ed45f3a72`、`800e274619`）**：11 个 ENV 钩子类文件 + 1 个 pre-push 夹具，隔离全局 `core.hooksPath`；`test_setup_uv_pin` 改判 DELETE-REMOVED，重写为不依赖已删 `backend/Dockerfile` 的断言。
- **修改（A3 `1196485da2` / A4 `5e10e1f360` 相关）**：`app/test/fork_lane_exclude.txt`（37 条 UPSTREAM-ONLY）与 `fork_lane_known_red.txt`（1 条 ENV）。
- **修改（Z `b4c2b591dd`）**：删 `app/test/unit/local_currency_price_test.dart` 里读已删 `backend/config/checkout_currency_format.json` 的子测试（DELETE-REMOVED 遗漏），保留两个自足断言与 region 测试。
- **引用清理（A3）**：20 个 failure-class JSON 去掉指向已删文件的 `canonical_prevention_artifact`/`scope_hint`；`.github/agent-docs/mobile-release-process.md` 去掉死指针；`check_agents_md_lean.py` 补 `backend-go/AGENTS.md` 预算（见 10.5 取舍 a）；changelog `{"kind":"none"}` 片段。这些类现无 guard，保持 `status: open`，交规划者决定是否另行 lifecycle PR。

**Feature-flag 登记（G、H）结论**：`config/feature-flags.yaml` 的重复 key 与 fork 缺 `origin/main` 的登记检查已理顺，两种写法 `python3 scripts/check_feature_flag_registry.py` 与 `PRE_PUSH_BASE_BRANCH=xiaowo-main python3 scripts/check_feature_flag_registry.py` 均 exit 0。

- G（`b446df5a4c`）按代码读不读判定 14 个重复 key：`clients_refactor` 保留（`client_refactor_flags.dart:17` 读）；其余 13 个退役（`onboarding-variant`、`clients_boundary_evidence`、`clients_from_segments_chunks`、`custody_capture_committed_release`、`desktop-contextual-upsells`、`desktop-plan-storefront`、`mobile-chat-apps`、`mobile-contextual-upsells`、`mobile-on-device-overflow`、`mobile-plan-storefront`、`paywall-variant`、`screen_activity_lossless_sync`、`summary-generation-v2`，全仓无读取）。纯删登记行，不改运行行为。
- H（`635579485f` 等）：`OPS_KILL_DEFAULT_OFF_ALLOWLIST` 清空（`PARAKEET_*` 属已删后端、无读取），`test_dec_btr_001` 改用虚构 allowlist、两条断言保留；`clients_refactor` 的 Dart 端 `serving` 固定 `false`（与 macOS `ClientRefactorFlags.swift` 一致，执行 2026-11-30 退役记录，fork 无 PostHog key 本就是 false）；`mobile-session-replay` 当时加 extension 到 2026-12-09，**2026-12-08 机主决定不保留**（见 §10.9，已退役删除）；9 个只被已删 Python 后端读的 key 移到 `retired:`；9 个被 `ac6cdbdbff` 误删、但 `reliability_flags.dart` 仍读的 key 从 `7a93090c0d` 原样恢复到 `flags:`。登记文档用 `render_feature_flag_registry.py --as-of 2026-11-30` 重生成，未手改。
- 登记检查基线（`6e2668c82b`）：fork 无 `origin/main`，改为依次取 `origin/$PRE_PUSH_BASE_BRANCH`、`origin/main`、`origin/HEAD`；上游有 `origin/main` 时行为不变。

### 10.3 新增用例（A4）

| 文件 | 内容 | L1 | L2 |
|---|---|---|---|
| `app/test/unit/phase1_vision_frozen_test.dart` | 全新偏好 `chestCameraEnabled == false`，getter 跟随存储值 | 4/4 | 4/4 |
| `app/test/unit/phase1_brand_guard_test.dart` | 只读解析 zh/en ARB，`\bOmi\b` 命中 ⊆ 技术白名单 ∪ 24 项待改名登记；dev/prod `app_name` 为「小蜗 Dev」「小蜗助手」 | 同上 | 同上 |
| `tools/flutter_backend/test/phase1_audio_retention_test.dart` | 31 天前的 `conversation_audio` 被 `sweepConversationAudio(30d)` 清理、29 天保留、留存会话 `audio_files` 非空 | — | L4 205/205 |
| `app/tool/test_fork_lane.sh` + `app/test/shell/test_fork_lane_test.sh` | 小蜗通道运行器：读排除/known-red 清单，清单外失败退出 1，缺理由退出 2；shell 自测 19 条断言全过 | — | exit 0 |
| `app/tool/real_device/phase1/`（README + `wal-report.sh`，Z `1a826cab8f`） | 真机脚本入库，序列号作参数，不含硬编码 | — | — |

24 项待改名品牌文案全部是用户可见的 Omi Pro / Omi Cloud / Omi Glass（技术用法白名单为空），逐项登记在 `phase1_brand_guard_test.dart` 的 `pending` 映射，本轮不改 ARB。

### 10.4 真机结果

B1（R-01 修复前）：两台 D3 均 **Fail**，`LateInitializationError: Field 'opus' has not been initialized`，无对话；D5/D8/D9 因解码失败不可归因。B2（F 修复 `fix/sync-opus-worker` 合入后，用小蜗签名覆盖安装，数据保留）：R-01 确认修复。

**phone（K40）**

| 用例 | B2 结果 | 说明 |
|---|---|---|
| D3 录音 → 对话 | **Pass（转写差，R-04）** | POST 202 → job 全部 completed；120 条 WAL 全 synced；14 个对话，详情页有 `transcript_segments` |
| D5 再听一遍 | **Pass** | 详情页「从这里播放」可播（来自本地保留音频）；后端 `audio_files=[]`、`conversation_audio=[]` |
| D8 上传期间不丢音 | **Pass（部分等价）** | 881 s / 21 条 WAL 首尾相接，最大缝 0 s；期间单次 POST 94 s，录音未断 |
| D9 静音 2 分钟 | **Fail** | 新增 1 个对话 `*shrieking* *shrieking*`（whisper 环境噪声幻觉，R-05）；同窗口多数 job `skipped_silence=1` |
| D6 总管问答 | Blocked | 仍无激活 LLM（`{"llm":[]}`），不填密钥 |
| D10/D11 | — / Pass | D10 未复测（B1 已 Pass）；D11 `install -r` Success，inode/firstInstallTime 不变 |

**tablet（Pad 2 Pro）**

| 用例 | B2 结果 | 说明 |
|---|---|---|
| D3 录音 → 对话 | **Pass（转写差，R-04）** | POST 202、job completed；2 个对话，详情有 `transcript_segments` |
| D5 再听一遍 | **Fail（平板）** | 详情页「音频不可用」；logcat `Audio playback failed …: unavailable`；后端 `audio_files=[]`（R-06） |
| D9 静音 2 分钟 | Pass | 保持 2 个对话，无新增 |
| D11 | Pass | `install -r` Success，数据保留 |

B1 已覆盖的其余项（手机与平板）：D0/D1/D2/D4/D7/D12 Pass；D10 重启自恢复 Pass；D11 覆盖安装保数据 Pass。F1（开关文案本地化）已修；F2 部分（渠道名仍有英文）；F8（内嵌后端端口随引擎重建变化）复现，应用正常。

### 10.5 两处需要留意的取舍（原文）

a. `.github/scripts/check_agents_md_lean.py` 给 `backend-go/AGENTS.md` 加了预算条目（文件随上游同步进来、一直没有预算；`backend-go` 待决，决定后连同条目一起删）。

b. `test_check_release_process_guards.py` 删掉了依赖上游提交 `4e391ee7`、`11ac6d9e` 的历史父版本探针（这两个提交在 fork 改写历史时已不存在；`git cat-file -e` 均 `fatal: could not get object info`）；当前守卫的拒绝行为仍有测试（`test_exact_contract_rejects_*` 保留）。这是覆盖损失：无法复活被重写掉的上游提交，「父版本曾放行 bypass」的回归证明不再有。

### 10.6 缺陷清单（现象、证据、怀疑位置）

- **R-04 端侧 whisper 转写质量与语种判定不可用 · 中**：`ggml-tiny.bin` + `Auto-detect` 下中文被识别成日/泰/韩或乱码（如 `おちにじゅうきのガミを置いてるな…`、`收集 麥克和路音 色石…`）。证据 `phone-conversations.json`、`tablet-conversations.json`。怀疑 `app/lib/local_backend/on_device_surfaces.dart` 的 `OnDeviceWhisperSttSurface`（multi 自动语种）与 `on_device_models.dart`（仅 tiny）。**手机默认改用 SenseVoice 后缓解**（`9acfaebff2`）：新装走 SenseVoice，whisper 仅在 SenseVoice 模型缺失时兜底；过滤规则未改。
- **R-05 静音/噪声仍造幻觉对话 · 中**：手机 2 分钟静音窗口新增 `sync-216df3a151ec18f0`（`*shrieking* *shrieking*`）。怀疑 `tools/flutter_backend/lib/src/router.dart` 的静音门槛 `isSilentEnergy` 只按能量、未过滤 whisper 幻觉标记。**手机默认改用 SenseVoice 后缓解**（`9acfaebff2`）：S 阶段实测 SenseVoice 对底噪多数回 `。` 被 `isHallucinationShaped` 过滤；过滤规则与门槛未改（机主未选「加 VAD 和规则修幻听」）。
- **R-07 硅基流动语音识别 404 · 中（已修 `03f099ca37`）**：siliconflow 卡片的 ASR 走 `<base>/v1/transcribe`，base 已含 `/v1` → `/v1/v1/transcribe` 404。改为 OpenAI 风格 `<base>/audio/transcriptions`（multipart `file`+`model`、Bearer），`local-stt` 行为不变。红证据 `runs/K/red.txt`，实测 `runs/K/smoke.txt`。
- **R-06 手机麦批次对话无法「再听一遍」（平板实测）· 中**：平板详情「音频不可用」，logcat `Audio playback failed …: unavailable`；两台 `GET /v1/conversations/<id>` 均 `audio_files=[]`/`conversation_audio=[]`。对应 PLAN §9.2：`POST /v2/sync-local-files` 不写 `conversation_audio`。怀疑 `tools/flutter_backend/lib/src/sync_local_files.dart` 落库段。
- **R-03 平板 Flutter 语义不向 uiautomator 暴露文本（可测性）· 低**：平板 `uiautomator dump` 所有节点 `text=""`（同 APK 在手机正常）。平板断言改用截图 + 后端 JSON。非产品功能缺陷。
- **R-02 adb 守护脚本误拒 `input swipe` · 低（测试工具）**：`kit/bin/adb` 的 `shell-danger` 正则 `wipe` 无词边界，`input swipe` 被拒（退出码 97）。本轮改用 `input motionevent`。建议改 `(^|[^[:alnum:]_])wipe`。
- **F2 通知渠道名仍有英文 · 低**：`NotificationChannel omi_sync_transfer_channel mName=小蜗 Recording Sync`，含英文但无 "Omi"。

R-01（手机麦批次全部解码失败，opus 未在 worker isolate 初始化）已由 F 修复：`tools/flutter_backend/lib/src/sync_local_files.dart` 在 `defaultOpusFrameDecoderFactory()` 前按 isolate 调 `_ensureOpusInitialized()`；引入提交 `9fd6841a71`；回归测试 `test/sync_local_files_worker_test.dart` 用真 opus 帧走真 `Isolate.run`，先红后绿；B2 真机确认修复。

### 10.7 未验证项

- D6 总管问答：无 LLM 路由（两台 `{"llm":[]}`），Blocked，不填密钥。
- 平板 uiautomator 不暴露文本（R-03）：平板断言以截图 + 后端 JSON 为准。
- 真人近距离说话：仍为外放拾音；>4 min 单段连续上传、低电量/省电、挂坠 BLE 并发未测。
- iOS / 桌面：不在范围，保留不动。`backend-go/` 与 `backend-go-checks.yml` 已由机主 2026-12-08 决定删除。
- 首次装包后一次同意页/声纹引导（B1 观察项）：再 `install -r` 不再出现，inode/firstInstallTime 未变，未确认是既有状态还是引导状态。

### 10.8 待决（除 §9 外，Z 追加）

a. 登记里来自上游的 review、ramp 期限从 2026-12-15 起陆续过期（最早 `custody_durable_audio_release`），之后触发该检查的推送会再次失败，需机主定 fork 怎么处理这些期限。
b. ~~`backend-go`~~ **已决定（2026-12-08）**：整目录删除，`backend-go-checks.yml`、`go_port_tasks.py` 与其测试一并删除，`ci-budget.yaml` 的三条 job 与该 workflow 条目、`check_agents_md_lean.py` 的预算条目同时移除，问题随之消失。
c. `product/failure-classes.md` 等文档还提到已删的后端路径。
d. 20 个 failure-class 因守卫文件被删而现无 artifact（保持 `status: open`），文档未定义「因守卫被删而退役」流程，待决定是否走 lifecycle PR。
e. `scripts/dev-harness/tests/spine` 8 个 spine 注册测试仍 `ModuleNotFoundError`（append-only 契约保护），需独立 lifecycle PR。

### 10.9 机主 2026-12-08 的三个决定（J 阶段落实）

机主 2026-12-08 原话：「原声默认7天，可在设置中配置，最长30天。backend-go去掉。mobile-session-replay不保留。」

- **mobile-session-replay 不保留**：删除 `session_replay.dart`、`session_replay_gate.dart`、`session_replay_test.dart` 与对应 changelog；`main.dart`、`production_shell.dart` 去掉 `SessionReplayScope`；`posthog_adapter.dart` 改为固定 `config.sessionReplay = false`；`mobile-session-replay` 移入 `retired:`（2026-12-08，原因「机主 2026-12-08 决定不保留：小蜗不做录屏回放，代码已删除」）；登记文档用渲染脚本重生成，`check_feature_flag_registry.py`（含 prepush 模式）exit 0。
- **backend-go 去掉**：整目录 298 个 tracked 文件 + `backend-go-checks.yml`、`go_port_tasks.py`、`test_go_port_tasks.py` 删除；`ci-budget.yaml` 清掉三条 job 与 workflow、`check_agents_md_lean.py` 去掉 `backend-go/AGENTS.md` 预算条目。
- **原声保留**：一个设置 `localAudioRetentionDays` 决定手机原声与端侧后端原声的清理天数，默认 7、设置页给 1、3、7、14、30，最长 30。端侧后端经 `LocalBackendServer.start(audioRetentionDays:)` 与 `POST /v1/users/audio-retention` 拿到同一设置，独立运行时默认 7，越界 clamp 到边界。去掉「始终保留」与「自动删除已同步副本 N 天」，「始终保留」升级后按 30 天；2 GB 上限与「没上传、没确认的音频不删」不变。相关 invariant `INV-CAP-1`（`product/invariants/pendant-audio-retention.md`）未改变本轮的捕获/保留边界，PR 正文引用它。

### 10.10 机主 2026-12-08 的后续决定（K 阶段落实）

机主 2026-12-08 原话（在 J 的三个决定之外）：「修硅基流动转写接口」「手机默认改用 SenseVoice」「只把卡名改成系统语音」。

- **R-07 修复（`03f099ca37`）**：硅基流动卡片的语音识别原来发给本地 worker 的 `POST <base>/v1/transcribe`，因 base 已是 `.../v1` 变成 `/v1/v1/transcribe` → 404。新增 OpenAI 风格客户端 `POST <base>/audio/transcriptions`（multipart `file` + `model`、`Bearer`），PCM 先包成 16 kHz 单声道 wav；siliconflow 卡与开启了语音识别的 `custom` 卡走它，`local-stt` 仍走 `/v1/transcribe`。minimax/qwen/unisound/doubao 各自协议的 ASR 仍未接入，链会跳过它们。真实冒烟 1 次请求，返回中文转写（`runs/K/smoke.txt`）。
- **SenseVoice 默认（`9acfaebff2`、`8afa070462`）**：端侧后端的 ASR 默认链改为 `local-sensevoice` → `local-whisper` / `local-stt` → siliconflow / unisound。新装手机在引导后台下载 SenseVoice 模型（约 240 MB），whisper 仍可在设置选；SenseVoice 未下载、whisper 已下载时用 whisper；用户明确改过的链原样保留，未改的旧默认链升级时迁移到新默认。设置里的「此手机」（whisper.cpp live）沿用原引擎未动，见 `app/lib/services/on_device/README.md`；R-04/R-05 因默认改用 SenseVoice 而缓解（S 阶段实测 SenseVoice 中文大致对、底噪多数被过滤），过滤规则未改。
- **朗读卡改名（`233497e946`）**：手机版（内嵌后端给 `local-tts` 注入 `OnDeviceTtsSurface`）朗读卡显示「系统语音」，默认引擎为小米 `com.xiaomi.mibrain.speech`，系统无音色可选、默认女声；单独运行的后端（真连 speaches）保持原名。只改名，音色列表、默认地址、行为不变。
- **通道数字**：L1 11933 过 / 10 skip / 4 败（仅 objectbox known-red）；L2 见 `runs/K/report.md`；L4 217 过（J 209 + R-07 2 + 默认 2 + 迁移 2 + 卡名 2）。R-01 之外本轮无新增已知失败。
- **缺陷清单**：R-07 标为**已修**（`03f099ca37`）；R-04、R-05 记为「手机默认改用 SenseVoice 后缓解，过滤规则未改」。

### 10.11 机主 2026-12-09 的决定（L 阶段落实）

机主 2026-12-09 原话：「此手机也改用 SenseVoice」「下载不限网络，保持现状」。

- **「此手机」默认改用 SenseVoice（Path A，whisper.cpp live）**：设置 › 录音与转录 › 转录 › 此手机 在安卓上原用 whisper.cpp（`SttProvider.onDeviceWhisper` → `OnDeviceWhisperProvider`，5 秒窗口 `PurePollingSocket`），现新增 `OnDeviceLiveProvider`（`app/lib/services/sockets/on_device_live_provider.dart`）作为安卓 live 识别器：每窗口整段经进程级 `SenseVoiceDecoder`（与内嵌后端同一 worker isolate、同一 `local-sensevoice` 模型，只加载一份）转写；语言自动识别、开 ITN。只有标点/空白的结果当作没有内容，沿用空结果处理（不吐字但推进音频时钟）。
- **引擎选择规则（`chooseLiveEngine`）**：设置里明确选过某 whisper 尺寸（非 tiny/非空）的 → 保留 whisper；内存不足（<3.5 GB，复用设置页的低配门槛）→ 回退 whisper；否则 SenseVoice 已下载 → SenseVoice，SenseVoice 未下载但 whisper 已下载 → whisper，都没下 → 默认 SenseVoice 待下载。whisper 仍可在设置里选。
- **共用一份模型与识别器**：`FreemiumTranscriptionService` 就绪判断、`OnDeviceSttPreparer`、设置页「此手机」下载入口与共享模型检测都改用 `local-sensevoice`（与内嵌后端同一文件树 `<app support>/models/`），已下载的 SenseVoice 不重复下载；live 路径不释放 SenseVoice worker（进程级、后端也在用）。
- **设置页下载**：默认下载 SenseVoice（约 240 MB，`kOnDeviceModelSizeBytes['local-sensevoice']`），不再下载 whisper tiny 75 MB；whisper 尺寸仍在模型选择里可见、选了才下 ggml。
- **网络**：与 K 一致不限网络（`ModelBootstrap` / `downloadOnDeviceModel` 不判 Wi-Fi；背景准备 `OnDeviceSttPreparer` 仍守 Wi-Fi）。
- **iOS 不改**（用 Apple 识别）。
- **通道数字**：见 `runs/L/report.md`。

### 10.12 机主 2026-12-09 B4 之后的决定（M 阶段落实）

机主 2026-12-09 上午原话：「按建议修，删 B3/B4 测试对话」（删对话由 C 阶段在手机上做）。本阶段在 `test/phase1-refresh` 修 B4/B3 发现的七项缺陷。

- **D-B4-1（高，此手机手机麦克风录音不转写）**：手机麦克风批量泵（`PhoneBatchMicPump`）在「此手机」下把 WAL 打 `onDeviceOnly`（`mobile_batch_buffer` 新增 `phoneOnly`，`mobile_standard_batch.route` 透传，泵与批量车道按 `onDeviceSttSelected` 判定），端侧转写器 runner 收下并转写：`home/page.dart` 在选「此手机」时也建 runner；runner 新增 `phoneMicTranscriber` 注入点，手机麦群短路 sherpa（不触发 sherpa SenseVoice 二次下载）、`onlyPhoneMic` 时忽略充电/调度立即转写、跳过 iOS 摘要并始终把文字交给内嵌后端（`keepEverythingOnDevice` 为真也算）。转写引擎用 L 阶段的 `OnDeviceLiveProvider`/`chooseLiveEngine`（默认 SenseVoice，whisper 回退同 L），共用 `SenseVoiceDecoder.instance` 与 `models/asr/`。
- **D-B4-4（低，换转录方式后积压不动）**：`CaptureController._transcriptionSettingsChangedBody` 在转录方式切换时同时唤醒上传协调器（`WakeTrigger.foregrounded`，普通 WAL 立即补传）与端侧 runner（`transcribeNow`，打了 `onDeviceOnly` 的立刻转写），不用切前后台。打了 `onDeviceOnly` 的 WAL 仍不因换回「小蜗云端」而上传——照 CUSTODY 的 `onDeviceOnly` 规则保留在手机等转写。
- **D-B4-2（中，只有标点的结果也建对话）**：后端 `_syncLocalFilesUpload`（`router.dart`）与 runner `_process` 在 `text.isEmpty` 外新增「去掉标点/空白后为空」判断（`hasNoWords`/`hasVisibleWords`，与 `on_device_live_provider` 第 162 行同正则）。后端走 `skipped_silence`，runner 全丢弃时走 `OnDeviceNoSpeech`。
- **D-B3-1（中，升级后 SenseVoice 下完前被 whisper 兜底）**：新增 `SenseVoiceDownload.inProgress`。三个 SenseVoice 下载入口（`ModelBootstrap.ensure`、`OnDeviceSttPreparer._prepare`、设置页 `_downloadModel`）在下载前/后置位；`SyncProvider` 的 `autoUploadEnabled` 在 `inProgress` 时关掉自动上传，等待 WAL 排队、下完自动续（手动 Sync 仍上传）。五段空档覆盖升级启动时自动同步与 SenseVoice 下载几乎同时开始的情况。
- **D-B4-3（低，此手机页模型框和就绪行对不上）**：SenseVoice 生效时「模型」框改名为「whisper 备用模型」，框下一行新 key 说明「选 tiny 以外的尺寸，会改用 whisper 转写」。新 key `whisperBackupModelLabel`/`whisperBackupModelHint`，49 语言配齐。
- **D-B3-4（低，原声说明旧规则）**：`storeAudioDescription` 改为写实：保留天数在设置里选（1、3、7、14、30 天，默认 7）、上限 2 GB、尚未上传的音频不删。去掉「始终」。
- **D-B3-6（低，无用 key）**：`chestCameraVideoTitle` 全仓无引用，删除（ARB 4903→4901 keys）。

只记录不修三项：D-B3-2（平板收音问题，B4 V4 已判定为拾音/音量）、D-B3-3（总管问答不参考近期对话，后端缺检索，另行设计）、D-B3-5（API 换识别主卡后 SenseVoice 退出链，存储模型固有）。通道数字见 `runs/M/report.md`。

### 10.13 机主 2026-12-09 下午的决定（N 阶段落实：系统优先 → 本地 → 云端）

机主 2026-12-09 下午的决定：「复用手机上能复用的辅助设施和无障碍功能」，「此手机」也可用会联网的系统语音识别。链条：无障碍（系统能力）为主 → 无障碍不可用或没给权限优先本地模型 → 本地模型没下载或用户指定云端 API key 用云端。新分支 `feature/phone-a11y-chain`（接在 PR #11 后），另开 PR，不含手机真机测试（由后续 B6 阶段补）。

- **拿来机主提交**：`cfe88dda4c`（`XwAccessibilityService` 读屏桥、`read_screen`/`open_accessibility_settings` 设备工具、`local-asr-system` 系统识别卡）cherry-pick 为 `1c9903dfd0`，无冲突，保留作者与说明。
- **转写链（后端）**：默认 ASR 路由由 `local-sensevoice → …` 改为 `local-asr-system → local-sensevoice → local-whisper → local-stt → siliconflow → unisound`；`ProviderSettings.decode` 把仍是任一旧默认（2026-12-08 的 SenseVoice 链、更早的 local-stt 链）的 untouched 设置迁到新默认，读者改过的不动。逐步在抛 `SttException` 时退下一步。
- **短窗入口跳过系统识别**：`/v4/listen`（约 6 秒一窗）与 `/v2/voice-message/transcribe-stream`（约 4 秒一批）每段重启识别器，一次性系统识别启动太慢，改用 `sttSurfaceNoSystem()` 从本地模型起。整段入口（`/v2/voice-message/transcribe`、`/v2/sync-local-files`、runner）保留系统优先。
- **此手机整段（runner）**：`OnDeviceLiveProvider` 新增 `preferSystem`；手机麦整段（`transcribePhoneMicWav` 由 `home/page.dart` 以 `preferSystem: true` 构造）走系统识别（`local-asr-system`）；5 秒实时窗口不传，仍从 SenseVoice/whisper 起。系统识别只在 Android 13+、有识别服务、有录音权限时可用（`SystemAsrPlugin.available`）。
- **读者自选优先**：显式选过 whisper 尺寸 → whisper 胜过系统步；把云端卡设成主卡 → 云端胜过本地模型（`_setRoute` 保留其余步为 fallback，修 D-B3-5：换主卡不再丢 SenseVoice 等步骤）。
- **朗读链核对**：现默认 `local-tts`（系统引擎）→ `local-tts-sherpa`（Melo）→ `unisound`，与「系统 → Melo → 云端」一致，未改。
- **读屏**：无障碍服务开着就用；没开或没权限时 `read_screen` 返回 `accessibility_disabled` 并带 `next_tool: open_accessibility_settings`（已有测试覆盖，未改）。
- **界面文字**：`onDeviceSetupAudioStays`（此手机设置/引导的隐私行）由「音频会保留在你的手机上，直到转录完成」改为「录音在你的手机上转成文字：先用手机系统的语音识别（可能联网），再用手机上的本地模型」，49 语言配齐。
- **通道数字**：见 `runs/N/results.json`。
### 10.14 机主 2026-12-09 晚的决定（M2 阶段落实：修 D-B5-1）

机主 2026-12-09 晚原话：「D-B5-1 也修进 PR #11」。B5 真机（`runs/B5/report.md` §7）复测 M 的五项修复全部按预期生效，只留 D-B5-1：**设置页把「手机麦克风录音」关掉再打开后，看不到 `[PhoneBatchMic] state …`，不新增 `audio_omimobilebatch*.bin`/`.batch-journal`，`wals.json` 不变**，持续十多分钟；强制停止再冷启动（boot 路径 `_installPhoneBatchMicPump`→`pump.start()`）后立即恢复。

- **根因**：开关走 `settings_groups.dart` 的 `_setPhoneMicBatch`——关用 `pump.stop()`（未 await），开用 `pump.start()`。`PhoneBatchMicPump.start/stop` 原本是两个各自 `async` 的函数，没有串行化。关后立刻再开时，旧的 `stop()` 还没跑完（它在 `_hostApi.stop()` 之后还要 `await` 一次留帧排空），新的 `start()` 已在它的等待窗口里设好了新会话的 `_encoder`/`_recordingSessionId`/`_running=true`。随后旧 `stop()` 的尾巴继续执行：销毁 `_encoder`、把 `_recordingSessionId` 置 null。结果泵 `_running` 仍为 true，原生也在跑，但 `onAudioFrame` 过了会话闸后进 `_routeFrame` 时 `_recordingSessionId == null` 直接返回——每一帧都被丢，既不写 WAL 也不打 state 日志，直到冷启动重建整个实例才恢复。正是 B5 的现象。
- **是 PR #11 改出来的，还是 fork 原有**：fork 原有。开关与泵的并发竞态自 `4c9aed7d26`（fork 的 phone-mic 帧泵首次提交）就在；PR #11 的 M 提交 `c4c7721bde`（打 `onDeviceOnly`）、`fd24e62b00`（runner 转写）、`1ea8696a38`（切转录方式唤醒）都没碰 `settings_groups.dart` 或泵的 start/stop 并发。`PhoneMicFlutterApi.setUp` 只在本进程 `_installPhoneBatchMicPump`（boot）设一次、dispose 时清，没有被反复覆盖/注销。原生 `PhoneMicController` 的 stop-drain 排队重启（`stopDrainInFlight`/`restartModeAfterStop`）本身是对的；缺陷纯在 Dart 侧。
- **修法**：`PhoneBatchMicPump` 加一条 `_lifecycle` 串行链，`start()`/`stop()` 都经 `_serial` 排队，前一个跑到完成再跑下一个。新 `start()` 一定最后跑、且跑在旧 `stop()` 全部收尾之后，旧的尾巴再清不到新会话的状态。冷启动路径（boot 只调一次 `start()`）、「此手机」与「小蜗云端」两种方式都照旧。
- **测试**：`phone_batch_mic_pump_test.dart` 新增两例——(1) 用一个「原生 stop 被闸住」的假通道，证明 start 在 stop 中途落地时帧照样写 WAL、会话 id 是新的一枚；(2) 反复关开四轮，每一轮 on 都封出独立录音、无需重启。两例在未修版本上均失败、修复后通过（red→green 已验证）。原生 Kotlin 侧缺陷不在这一段（Dart 串行化后原生排队重启不再被触发），未加 Kotlin 用例。
- **验证**：见 `runs/M2/report.md` 通道表，与 `runs/M/report.md` 的 M 通道一致，只允许 M 已说明的已知失败（objectbox 4 个；本机全局 `core.hooksPath` 造成的 shell 检查中断）。

### 10.15 机主 2026-12-09 晚的决定（R 阶段：颈环当耳麦、朗读默认本地、修 D-B5-2）

机主 2026-12-09 晚：Edge TTS 音质太差，不作手机默认朗读；颈环（Artone 3，经典蓝牙 A2DP+HFP）默认当耳麦用，而不只是耳机。R 阶段在本分支合并 PR #11 最新代码（M2 的 D-B5-1 修复），另修 B5 遗留 D-B5-2。

- **B5 结果（依据 `runs/B5/report.md`）**：M 的五项修复真机全部生效（此手机 1 分钟内出对话、不建静音对话、标点不建对话、原声说明正确），只留 D-B5-2（换转录方式后积压 WAL 停在 `miss`）；颈环已 A2DP+HFP 连接，播放走 A2DP、录音仍用手机麦且不切 SCO。B5 存储的朗读链主卡实为 `local-tts`（系统语音），回退 `local-tts-sherpa`（Melo）+ `unisound`（云端）；`edge` 只是 key-free 可选卡，并非主卡。
- **D-B5-2 修复**：手机麦 WAL 打 `onDeviceOnly` 后，runner 转出对话时仍停在 `miss`（其 `originalStorage` 为 null，`serverConfirmed` 为假），静音段抛 `OnDeviceNoSpeech` 进 30 分钟~1 天退避、永不终结。`persistOnDeviceConversation` 新增 `phoneMic` 参数（转出对话即置 `synced`），新增 `markPhoneMicNoSpeech`（确认无人声置 `synced`、保留音频），runner 对 `NoSpeech && 手机麦` 组终结处理；音频按原声保留规则不受影响。新增 3 例测试。
- **朗读默认**：`ProviderRouting.localDefaults().tts` 由 `local-tts → local-tts-sherpa → unisound` 改为 `local-tts → local-tts-sherpa`（只在用户自选时才用云端）。新增 `_migrateTtsDefault`：仍等于旧默认（带 `unisound` 或更早 `local-tts → unisound`）的未改动链迁到新默认，用户改过（含把云端设为主卡）保留；`_migrateAsrDefault` 改为只替换 ASR、不再连带覆盖 TTS。新增 3 例迁移测试。
- **颈环当耳麦**：`此手机` 手机麦录音默认改用 HFP 耳麦的麦克风。`HeadsetMicPolicy`（JVM 纯策略）在「设置开 + 有带麦耳麦 + SCO 路由就绪」时选 `HeadsetSco`，否则手机麦；`PhoneMicController` 在起引擎前进 SCO 路由（Android 12+ `setCommunicationDevice(TYPE_BLUETOOTH_SCO)`，更早 `startBluetoothSco`），引擎用 `AudioSource.VOICE_COMMUNICATION` 并 `setPreferredDevice(SCO)`；建不起来/中途断开/蓝牙关自动退回手机麦、录音不断；`teardownEngine` 退出 SCO 恢复 A2DP。Pigeon `start` 加 `useHeadsetMic` 参数；设置加「用蓝牙耳麦录音」开关（`useHeadsetMicRecording`，49 语言），`useHeadsetMic` 默认开。Kotlin `HeadsetMicPolicyTest` 6 例、Dart 泵测试 1 例覆盖。
- **朗读输出**：系统语音、Melo、云端朗读都经原生 `TtsPcmPlayerPlugin`（`USAGE_ASSISTANT` + `CONTENT_TYPE_SPEECH`）与 `flutter_tts` 回退；不录音走 A2DP，录音占通话通道时 SCO 双向可听到。未改 usage。
- **通道数字**：见 `runs/R/results.json`。

### 10.16 机主 2026-12-10 的决定（R2 阶段：修 B6 在真机发现的 8 个缺陷）

B6 在两台真机测 PR #15（`86b451863b`）后，除四项改动生效外，发现 8 个缺陷（`runs/B6/report.md` 第 4、6 节）。R2 在本分支逐一核对根因、修复并加测试，不碰手机；真机复测由后续阶段补上。通道数字见 `runs/R2/results.json`，每个缺陷的根因 file:line、修法与测试见 PR #15 正文「B6 之后（R2 阶段）」。

- **D-B6-1（中）升级后系统识别从不被调用**：N 的迁移只改 ASR 链，不补 accounts；新卡 `local-asr-system` 无 account 行，`resolve()` 跳过它。`ProviderSettings.decode` 现在补种缺失的 key-free 卡（只补缺、不动路由与用户已改的卡）。
- **D-B6-2（高）`read_screen` 永远到不了模型**：端侧后端 `deviceToolCatalog` 只有 search/propose。目录补上 `read_screen` / `open_accessibility_settings`（名字/参数与 `device_tool_surface.dart` 一致），模型能拿到工具、应用能应答 `accessibility_disabled → next_tool`。
- **D-B6-3（中）小蜗云端 + 蓝牙耳麦全被判静音**：真机 SCO WAL 解码 mean 13 / 峰值 435 / loudest 26，比手机麦低约 140×，锁定的 `isSilentEnergy` 门槛将其全扔。门槛不许动，改为 SCO 路由在采集侧施加固定 ×32 PCM16 增益（`HeadsetMicPolicy.inputGainFor`），把实测捕获抬到 mean ~416 越过门槛；手机麦路径增益 1（零拷贝）；软削波防波形翻转。
- **D-B6-4（低）升级后新进程第一次开手机麦不送帧**：首个 `start` 与 `PhoneMicFlutterApi` handler 注册竞态，最早帧被丢。`_start()` 先让出一个事件循环 turn 再起原生。
- **D-B6-5（中）关掉手机麦克风录音后仍在写 WAL**：OFF 的 `stop()` 未 await，后到的 start（耳麦 re-arm/启动/原生重试）把原生救了回来。泵加 off 闩（`disable/enable`），OFF 同步置位、`_start()` 在 disabled 时直接 no-op。
- **D-B6-6（中）试听不发声、▶ 误设当前语音**：本地 TTS 返回 WAV 而播放链只喂 MP3 解码器 → 0 帧无音轨；试听错误被笼统成「出错了」。`ProgressiveTtsPcmPlayer` 按 contentType 分流，WAV 直接解析 PCM16 喂同一原生播放器；试听失败显示真实原因（新 l10n key `voicePreviewPlaybackFailed`）；`OmiSettingsRow` 有交互 trailing 时不再整个合并成一个语义按钮，▶ 保留独立语义动作。
- **D-B6-7（低）卡片页换主卡不持久化**：`_setRoute` 只改本地 draft，PUT 只在底部保存按钮。换主卡即持久化（复用 `_save` 模式），D-B3-5 的旧主卡回退保留不变。
- **D-B6-8（低）音频已丢失的 WAL 永远 `miss`**：runner 对缺失文件静默跳过。`markAudioMissing` 把仅 on-device-only 的缺失 WAL 置 `corrupted`、记 `on_device_upload_failure='audio_missing'`、`syncedAt`，不删任何东西，音频仍在的 WAL 不受影响。

### 10.17 B6b 复测与 R3 阶段（修 B6b 在真机发现的 4 个缺陷）

B6b 在 `6ed896e3ba` 上复测 R2 的修复（`runs/B6b/report.md`）：D-B6-4/5/6/7 通过；另四个未过，R3 在 `wt-a11y` 的 `feature/phone-a11y-chain` 上逐一定位根因、修复并加测试（先红后绿），不碰手机。每个缺陷的根因 file:line、修法与测试见 PR #15 正文「B6b 之后（R3 阶段）」。

- **D-B6b-1（中）系统识别被包可见性挡住**：`targetSdk 36` 下合并 manifest 的 `<queries>` 无 `android.speech.RecognitionService`，AppsFilter 挡住 `com.xiaomi.mibrain.speech`，`isRecognitionAvailable()` 为 false，`local-asr-system` 永远退 SenseVoice。主 manifest `<queries>` 加该 intent（同一查询也覆盖 `LivePreviewPlugin` 的在设备端识别）；测试 `SystemAsrManifestQueryTest`（L3）。
- **D-B6b-2（中）批量录音 SCO 就绪竞态**：`setCommunicationDevice` 后立刻回读，MIUI 约 1 s 才切到 SCO，判定失败退回手机麦、×32 增益不生效，WAL 近静音被门槛丢弃。起引擎前短间隔轮询 `scoRouteReady()` 最多等 2 s（100 ms 间隔；2 s 为实测 ~1.05 s 的约 2 倍余量且低于 2 s stall 阈值），等到了用耳麦+×32、等不到退回手机麦并记 `warn`；引擎已跑在手机麦时 SCO 晚到由心跳重建到耳麦（不丢帧）。门槛与 ×32 数值不动。测试 `PhoneMicScoRouteTest`（L3，假端口）：晚到→耳麦(gain 32)、不来→手机麦(gain 1)、关机→不请求 SCO、运行中晚到→重建到耳麦、停止后→不再起引擎。
- **D-B6b-3（低）换 WAL 每 75 s 打 `Frames are empty`**：`_chunk()` 每 75 s（60+15）封口，手机麦 batch 的 10 s `_drainPhoneTail` 已把帧落盘，空缓冲触发正常空轮询；WAL 照常封口上传。空缓冲边界不再打这条。测试 `wal_chunk_empty_log_test.dart`。
- **D-B6b-8（低）22 条带对话的 legacy miss WAL 永不收敛（R2 D-B6-8 未覆盖）**：R2 的缺失文件分支在 pending 过滤内，pending 要求 `onDeviceConversation == null`，这 22 条都带对话。新增 `LocalWalSyncImpl.markMissingAudioWal`，对 `onDeviceOnly && status==miss` 且文件确实不在的行（带不带对话）统一置 `corrupted` + `audio_missing` + `syncedAt`，runner 在 intake 后调用一次；不删任何东西，音频仍在/正在转写的行不动。测试 `on_device_runner_test.dart`。

通道（最终 HEAD，对比 R2）：L1 12006 过 / 10 skip / 4 败（全 objectbox）；L2 PASS exit 0，11289 / 10 / 4（objectbox）；L3 BUILD SUCCESSFUL（含 4 个新测试类）；L4 端侧后端 225 过；L5 1583 过 / 8 skip / 8 收集错误 / 10 败（codex `core.hooksPath` ENV 伪影，同 R2）；L6 analyze 0 error / 93 issues、l10n 49 locales / 4905 keys；flag/event registry exit 0；preflight 30 通过。数字详见 `runs/R3/results.json`。
### 10.18 B6c 复测与 R4 阶段（修 B6c 在真机发现的 2 个缺陷：K40 启动闪退、平板此手机 WAL 停 miss）

B6c 在 `b01a8dd69c`（R3 head）上复测（`runs/B6c/report.md`）：K40 每次启动约 2.4 s（首帧后）闪退 `Bad file descriptor`，机主手机不可用（已装回 `6ed896e3ba` 恢复）；平板另发现「此手机」录的 WAL 切模式后停 `miss`。R4 在 `wt-a11y` 的 `feature/phone-a11y-chain` 上逐一定位根因、修复并加测试（先红后绿），不碰手机、不动 `isSilentEnergy`/`isHallucinationShaped`/`isNoiseHallucination` 与门槛、不动 ×32 增益、不动下载网络规则。根因/修法/测试详见 PR #15 正文「B6c 之后（R4 阶段）」。

- **D-B6c-1（高）K40 启动闪退 `Bad file descriptor`**：`SystemAsrPlugin` 在 `SpeechRecognizer.startListening` 返回后立即关掉 `EXTRA_AUDIO_SOURCE` 的 read 端，而 `startListening` 异步——识别服务在处理 start 消息时才把该描述符写进 Parcel（`IRecognitionService.startListening` → `ParcelFileDescriptor.writeToParcel`），先关即竞态成 `RuntimeException` 崩溃。启动时后台 runner 处理积压的 `omimobilebatch` 手机麦 WAL（K40 有 77 条 pending）→ `preferSystem` → 系统识别 → 闪退。修法：新增 `SystemAsrAudioPipe`，read 端保持到识别结束（`onResults`/`onError`/取消/超时）才关；`startListening` 抛异常则两端都关、回 `unavailable` 退下一个。同样坑的 `LivePreviewPolicy.startOnPipe`（on-device live-preview 识别器）也不再在 start 返回时关读端，改由 session 重启/停止时关。测试 `SystemAsrPipeTest`（Robolectric sdk 36）+ 改 `LivePreviewPolicyTest`（红先绿后）。
- **D-B6c-2（中）平板此手机 WAL 换模式后停 `miss`、worker 无限 RETRY**：后台 `OnDeviceBackgroundWorker` 构造 `OnDeviceRunner` 时不传 `phoneMicTranscriber`，phone-mic WAL 走 sherpa 路径，而平板只有 SenseVoice（无 whisper），`openEngine` 返回 null → `_process` 静默 `return`，WAL 保持 `miss`，worker 每 15 min RETRY 不标失败。修法：(1) 后台 worker 也接上手机麦转写（`transcribePhoneMicWav` + `preferSystem`，与前台同链）；(2) runner 在 phone-mic 组既无 transcribe 又无 sherpa 模型时抛 `PhoneMicNoEngine`，捕获后经新 `markPhoneMicFailed` 置 `unsupportedAudio` + `on_device_upload_failure='no_recognizer'`（音频与行保留）。另 `OnDeviceLiveProvider` 的系统识别失败改为退 SenseVoice 并 log 原因（D-B6c-1 的识别链兜底）。测试 `on_device_runner_test.dart`（无 transcriber + 非 sherpa → unsupportedAudio/no_recognizer）、`on_device_live_provider_test.dart`（系统失败→SenseVoice）。

通道（最终 HEAD，对比 R3）：L1 12010 过 / 10 skip / 4 败（全 objectbox，+4 新测试）；L2 PASS exit 0（objectbox 4 败）；L3 BUILD SUCCESSFUL（含 `SystemAsrPipeTest` +3、`LivePreviewPolicyTest` 改 1）；L4 端侧后端 225 过；L5 1583 过 / 8 skip / 8 收集错误 / 10 败（codex `core.hooksPath` ENV 伪影，同 R3）；L6 analyze 0 error / 93 issues、l10n 49 locales / 4905 keys；flag/event registry exit 0；preflight 30 通过。数字详见 `runs/R4/results.json`。真机复测由后续阶段按 `runs/R4/report.md`「给真机复测的方法」补上（K40 不再闪退、系统识别真的被调用、失败退 SenseVoice；平板此手机 WAL 有引擎出对话、无引擎 `unsupportedAudio`/`no_recognizer`）。

### 10.19 机主 2026-12-09 晚 / 2026-12-10 的决定（X 阶段落实：移除外部 SDK）

机主原话（2026-12-09 晚）：APP 备案声明「不使用外部SDK」，但应用里还有 Firebase、Google 和 Apple 登录、Intercom、PostHog，决定移除。2026-12-10 中午追加：`in_app_review` 会带进 Google Play 的组件（`com.google.android.play`），一并删掉应用内评分功能。分支 `chore/drop-external-sdks`（基线 `fdba11ef47`，最终 `30a42ae429`，13 个提交）。

- **改动**：删 Firebase（core/auth/messaging/crashlytics）+ Google/Apple 登录 + Intercom + PostHog + in_app_review；Gradle 插件/依赖、AndroidManifest meta-data、iOS AppDelegate/Podfile、`google-services.json`/`firebase_options_*.dart` 引用全清。崩溃与统计改本机 `DebugLogManager`（`CrashlyticsManager`/`LocalLogAnalyticsAdapter`），推送改本地通知，客服空实现，应用内评分功能与 ARB key（4903→4893）全删。身份用 `AuthTokenGateway` 接缝替掉 FirebaseAuth，uid 仍为 `local-dev-user`（`ensureLocalForkSignedIn`+`resolveStartupAuth`），`AuthService`/`AuthProvider` 读本地 `AuthUserSnapshot`。
- **APK 扫描**（`apkanalyzer dex packages --defined-only`，dev flavor debug，`OMI_LOCAL_FORK=true`/`OMI_EMBEDDED_BACKEND=true`）：改前 `runs/X/apk-before`（pr22 `15aa599ed2`，sha `4630f6fd…`）→ 改后 `runs/X/apk-after`（最终 `30a42ae429`，sha `57102f82…`）。`io.intercom` 142→0、`com.posthog` 19→0、`com.google.android.play` 11→0。`com.google.firebase` 67→5（只剩 `firebase.encoders*`）、`com.google.android.gms` 62→31、`com.google.android.datatransport` 17→17。这三类残留由两个仍在用的产品依赖经 Gradle 传递带入：`geolocator: 14.0.1`→`play-services-location: 21.2.0`（录音/对话定位），`in_app_purchase_android: 0.5.5`→`com.android.billingclient:billing: 9.1.0`→`transport`+`firebase-encoders`+`gms`（安卓订阅计费）。非被删 SDK 的主动集成，未自删，待机主裁定（详见 `runs/X/report.md` §4）。
- **通道数字**（最终 HEAD）：L1 `flutter test --concurrency=4` **11807 过 / 10 skip / 4 败**（4 败全 objectbox known-red；M2 11948，−141 见下）；L2 小蜗通道 **PASS**（11093 过 / 10 skip / 4 败，仅 objectbox）；L3 Gradle JVM **BUILD SUCCESSFUL**；L4 端侧后端 **218 过**；L5 **1582 过 / 8 skip / 8 收集错误 / 10 败**（全为 M2 记录的 `core.hooksPath` 伪影，删了 1 个 posthog 守卫测试故 1582）；L6 `flutter analyze` 0 error、l10n 49 locales / **4893 keys** 通过、flag/event registry 均 OK。
- **−141 对账**：整文件删 26 个 Dart 测试（含循环展开共 129 注册用例）+ integration 1 + 修改文件净 −12 ≈ 141（逐文件表见 `runs/X/report.md` §6），全部是被删的登录/评分/PostHog/Firebase 专属测试；objectbox 4 known-red 不变。

### 10.20 机主 2026-12-11 的决定（X2 阶段落实：删 Play 计费、定位改用系统定位）

机主 2026-12-11 原话：X 做完后 APK 里还有两处 Google 组件——删掉 Google Play 计费；定位改用手机系统自带的定位，对话照样记下录音地点。分支 `chore/drop-external-sdks`（接在 X 后，基线 `a6d849219e`）。

- **改动**：
  - **计费**：删 `in_app_purchase_android`/`in_app_purchase_platform_interface`、`services/billing/play_billing.dart`、`backend/http/api/play_billing_api.dart`、整条购买流程（`services/experiments/paywall_experiment.dart`、`pages/paywall/*` 9 文、`settings/widgets/plans_sheet.dart`、`yearly_switch.dart`、`cancel_subscription_sheet.dart`、`settings/widgets/plans/*` 除 `plan_display_name.dart` 与 `plan_storefront`/redeem 外全删），以及各页的购买/升级入口（`usage_provider` 的 Play getter 恒 false/null、`storefront_region` 的 Play 区域位、`payment.dart`/`plan_storefront_api.dart` 的 Play 预读、设置升级入口、on-device storefront meter、conversation locked upsell 等）。`showSubscriptionUI` 仍走 `showSubscriptionUiFor`（对 `localFork` 恒 false）。l10n 删 66 个购买专用 key（4893→4827）。只为被删代码写的 36 个测试文件删除，少量混合测试去掉购买断言。用量显示（usage/charts/free-minutes 数字、held-audio 状态、on-device 在本机转写）保留。
  - **定位**：去 `geolocator`（安卓带进 `play-services-location`）。新增 Pigeon 通道 `lib/location_interface.dart`（`LocationHostApi`，生成 `lib/gen/location_pigeon.g.dart` + Kotlin `LocationPigeon.g.kt` + Swift `LocationPigeon.g.swift`），安卓 `LocationHostApiImpl.kt` 用系统 `LocationManager`、iOS `LocationHostApiImpl.swift` 用 `CLLocationManager`；`ForegroundTaskLocationBridge.kt` 把同一 host 注册到前台任务自己的 engine。`ConversationLocationCapture` 对外 API 不变，内部改走通道 + 既有 `permission_handler`；`home/page.dart`、`foreground.dart` 跟着改；照旧仅前台、不加后台定位权限，先取最近位置否则取当前位置带超时，拿不到返回 null、不挡录音。
- **APK 扫描**（`apkanalyzer dex packages --defined-only`，dev flavor debug，`OMI_LOCAL_FORK`/`OMI_EMBEDDED_BACKEND`）：X2 改后 `runs/X2/apk-after2`（最终 HEAD，sha `43a2fe68…`）。`com.google.android.gms` 31→**0**、`com.google.firebase` 5→**0**、`com.google.android.datatransport` 17→**0**、`com.google.android.play` **0**、`com.android.billingclient` **0**、`io.intercom`/`com.posthog` **0**。剩余 `com.google.*` 仅 `material`/`common`(Guava)（来自 `awesome_notifications`）、`crypto.tink`/`gson`（来自 `flutter_secure_storage`）——AndroidX/安全库代码，不连外部服务，未自删（详见 `runs/X2/report.md` §4）。
- **通道数字**、**测试删除对账**、**未验证项**（iOS 未编译、L5 `core.hooksPath` 伪影、objectbox 4 known-red）见 `runs/X2/report.md`。

### 10.21 机主 2026-12-11 的决定（X3 阶段落实：手机麦克风录音也记下地点）

B8 真机（`runs/B8/report.md` §4.1 D-B8-1）发现：地点只在实时（项链）会话那条路里取（`capture_controller.dart` 的 `ConversationLocationCapture`），手机麦克风录音的两条路——「小蜗云端」上传 WAL、「此手机」端上转写——从来不取地点，端后后端也只回一个空的 `POST v1/users/geolocation`，对话里没有地点。X2 之前也这样，不是 X2 改坏。机主 2026-12-11 决定：手机麦克风录音生成的对话也要记下地点。分支 `chore/drop-external-sdks`（接在 X2 后，基线 `4507329eb5`）。

- **改动**（全是只加不改，便于将来和 PR #22 合并）：
  - `app/lib/services/phone_mic/phone_mic_location.dart`（新）：每段录音开始取一次地点，走 `ConversationLocationCapture.capture(promptIfDenied:false)`（复用实时路的权限与前台系统定位通道，不加新权限、不申请后台定位、不新增弹窗时机）；没权限/系统定位关/取不到一律 null，录音照常完成。应用在后台系统不给位置，缓存最近一次前台取到的地点（带时间），超 30 分钟不用（30 分钟：录音通常发生在本人几分钟前就在的地方；通勤或跨城区办事已把人挪走）。
  - `phone_batch_mic_pump.dart`：开始录音时启动一次捕获（异步、不挡帧），地点落到 `_geolocation`，随 `MobileStandardBatch.route` 写进 WAL。
  - `mobile_batch_buffer.dart`：地点在文件打开后才解析到时，重写 journal 保存（`_checkpointJournal`），恢复照旧。
  - `capture_controller.dart`：实时路的捕获结果 `PhoneMicLocation.rememberForegroundFix` 共享进前台缓存，供后起的手机麦录音复用。
  - `on_device_runner.dart`：「此手机」 lane 把 `wal.geolocation` 放进 from-segments 请求 `geolocation` body。
  - 云上「小蜗云端」lane 复用既有 `X-Omi-Conversation-Geolocation` 头（`uploadLocalFilesV2` 已带 `batchWals.first.geolocation`）。
  - 端后后端 `tools/flutter_backend`：`conversations` 表加可用 `geolocation` 列（旧行空），`db.dart` migrate 加 `ALTER TABLE`；`store.dart` upsert/get/list 读写 JSON 的 `Geolocation.toJson()` 形状；`router.dart` 从 cloud header 与 from-segments body 落库；`pipeline.dart` title/notes 重写保留地点；单条与列表接口都返回 `geolocation`（no geocode，坐标只存在手机里，不发任何地图/地理编码服务）；删对话时随行删。
  - 详情页 `widgets.dart` `GetGeolocationWidgets`：有地点显示一行（无地址时显示经纬度一行，因为端上不做地理编码、没有地址可给；有地址仍走原地图渲染），没地点不显示。坐标不发给任何人。
- **测试**（修前失败、修后通过）：`phone_mic_location_test.dart`（有权限→取到并缓存；没权限/取不到→null 录音照常；缓存 30 分钟内复用、超 30 分不用）、`phone_batch_mic_pump_test.dart` 两个（有地点→WAL 带上；没地点→null 且录音照常）、`on_device_runner_test.dart`（此手机 lane 的 from-segments body 带 `geolocation` 且回读进对话）、端后 `router_test.dart`/`sync_local_files_test.dart`（cloud header 与 from-segments body 各落库并读回、无地点为 null、删除随行删）、`conversation_detail_location_test.dart`（详情页有地点显示、没有不显示）。
- **改到的函数**：`PhoneBatchMicPump`（构造 `location` 参数、`_start`、`_journal`）、`MobileBatchBuffer.append`、`ConversationLocationCapture` 上游 `capture_controller._captureSessionLocation` 一处、`OnDeviceRunner._process` 的 from-segments metadata、end 侧 `ConversationStore.upsert/get/list`、`Conversation` 构造 + `toJson`/`fromJson`、`LocalDb.schema/migrate`、`ExtraRoutes`/`Router._syncLocalFilesUpload`/`_parseConversationFromSegments`、细节 `GetGeolocationWidgets`。
- **通道数字**：见 `runs/X3/report.md`。

### 10.22 机主 2026-12-11 傍晚的决定（I1 阶段：按顺序合并 PR #15、#23、#22）

机主 2026-12-11 傍晚原话：「这四个 PR 合并了」。先把三个叠在 `test/phase1-refresh` 上的 PR 依次用合并提交并进本分支（推送后 GitHub 自动标已合并），最后把 PR #11 合进 `xiaowo-main`。详见 `runs/I1/report.md` 与 PR #11 正文「合并 PR #15、#23、#22」一节。本计划文档在合并过程中按「两边小节都留、编号接着排」处理冲突。
### 10.23 机主 2026-12-09 晚的决定（Q 阶段落实：按意思搜、给说话人起名、每日总结）

机主 2026-12-09 晚决定：三个新功能都做，照默认做法**新开一个 PR**（base `test/phase1-refresh`，接在 PR #11 后面），移除外部 SDK 排在其后（X 阶段）。工作分支 `feature/recall-speakers-recap`，工作树 `$XW_ROOT/wt-q`，不合并、不改 PR #11 / PR #15、不碰手机。

**改前 / 改后的数据流**（细节见 `runs/Q/report.md`）：

- **按意思搜聊天**：改前 `v1/conversations/search` 只比对标题、只看最近 50 条，且返回裸列表（应用解码器要 `{items,current_page,per_page,total_pages}` 信封，故整类搜索静默失败）；总管工具 `conversations/search`、`search-chunks` 也只做关键词。改后：每段对话拆成标题/概要/约 30 秒转写块，用本机 bge 算向量存进 `conversation_chunks`（签名不变则不重算）；有向量时按余弦排序并带 `match_snippets`，无向量时退回关键词（标题+转写，不再限 50 条）；删对话即删索引；后台补算按块可中断、下次接着做。`action-items/search`、`daily-summaries/search` 在有向量时也按意思重排。
- **给说话的人起名、下次认出来**：改前 `segments/assign-bulk`、`recording-speakers` 是空实现，`voice-matches` 恒空，`speech-samples` 不存。改后：分配落 `transcript_segments(person_id/is_user/speaker_label_source)`，改名/删人后对话显示跟着变；给某人起名时从保留期内的原声切段算 campplus 声纹（EMA 合并，只存本机），新对话按余弦三档（很像自动标名、有点像出确认提示、不像保持 `SPEAKER_xx`）；`speech-samples`、`voice-matches` 返回真数据。主人声纹在应用侧，不进人物声纹库。
- **每日总结**：改前 `buildDailySummary` 只列当天对话标题、点开才生成。改后：有大模型卡时用它把当天转写写成概要/要点/待办/决定/学到的/没解决的问题（字数上限、失败重试一次，再失败退回标题列表）；每天第一次拉取回顾列表时给前一天生成一次，已有则不重复生成。

**隐私**：每日总结只把转写文字发给用户自己配的大模型卡；声纹和向量只落本机 SQLite，不上传。

**通道数字**（最终 HEAD，对比 `runs/M2/report.md`）：见 `runs/Q/report.md` 通道表；只允许 M2 已说明的已知失败（objectbox 4 个；本机全局 `core.hooksPath` 造成的 shell 检查中断）。真机测试由后续阶段补上。

### 10.24 B7 在真机发现的问题（Q2 阶段落实）

B7 在 K40 上跑 PR #22（本三功能）时发现「三个功能在手机上没生效」，未写成报告即停。Q2 阶段逐条核实并修复，本轮分支不变（`feature/recall-speakers-recap`），加了应用侧测试。

**B7 看到的六个问题，核实后**：

- **D-B7-1（部分成立）**：手机录的对话不进按意思搜的索引。核实：只有 `POST /v2/sync-local-files`（小蜗云端同步上传）这条手机路不索引；「此手机」端上转写走 `from-segments`，本来就索引。修 `_processSyncedConversation` 补 `_indexConversation`（同 finalize），`a0aa64191c`。
- **D-B7-2**：搜索结果解码失败 `FormatException: Null field: title`。搜索项里 `structured.title==null`（对话还没标题），严格生成的 item DTO 不接受。改搜索解码逐项走 tolerant 的 `ServerConversation.fromJson`，空标题等回落空串，`e6a72e46ff`。
- **D-B7-3**：手机下载不了向量模型（local-embed / bge）。三处叠加——`requiredModelChannels` 漏 `embed`；搜索提示条只在有非空结果时渲染（缺模型偏偏搜索空，下载按钮不可达）；搜索内下载不上报后端、不显示进度。还有 `_SemanticSearchHint._check` 的 `ready != _missing` 守卫反向（模型缺失首载时 hint 永不渲染）。修 bootstrap 加 `embed`、hint 进空/部分结果分支、修正 `_missing`、下载后 `reportModelDownloaded`、按钮显示进度，`8bb374a684`。
- **D-B7-4**：两个声音的对话没分出说话人。两条手机路都不跑 `_applyDiarization`/`_autoLabelSpeakers`（只在 /v4/listen finalize 跑），且 sync 路不存原声，`_autoLabelSpeakers` 即便调用也因 `conversationAudio` 为空直接返回。sync 路保留原声后先分离再标名（`diarizationActive` 门控，阈值不变），`a0aa64191c`。
- **D-B7-5**：对话 `audio_files=[]`、`recording=false`，算不了声纹。sync 路把解码 PCM 只喂 STT，从不 `appendConversationAudio`。入对话时保留 16k 原声（受 7/30 天保留清理、不上传），`a0aa64191c`。
- **D-B7-6（原有设计，不改）**：112 秒两人对话被切成多段。一个录音按 60 秒上限 + 2 秒 VAD 静默封口封成多个 WAL，且 `sync-local-files` 每文件独立 `walConversationId`（按文件名 FNV 哈希，`4c9aed7d26` 2026-12-05）。`git blame` 证明封口阈值（2026-11-18/24）和命名都早于 Q，不是 Q 引入；改对话切分需机主决定，本轮只写报告。

**每日总结**：确认手机路对话进当天总结（`buildDailySummary` 只按 `started_at` 取，手机路都设了 `started_at`、`discarded=0`）；`GET /v1/users/daily-summaries` 触发 `ensureYesterdayRecap`，应用在对话列表/活动页/搜索都会拉到。无代码缺口，仅补测试。

### 10.25 B7b 在真机发现的问题（Q3 阶段落实）

B7b 在两台手机上复测 PR #22 head `ea8a15ee03`（`runs/B7b/report.md`）。按意思搜、起名/改名/删人、有大模型的每日总结通过；以下没过，Q3 逐条核修（分支 `feature/recall-speakers-recap`）。

**机主 2026-12-10 晚决定（Q3-notes）**：一段录音切多段（D-B7-6）照上游 omi 合并录音规则修，不再「本阶段不改」。

- **D-B7b-1**：下次认不出人。手机麦录到的多是别人（小蜗给听障机主看旁人说话），两条手机路却把每段都标 `is_user=1`，且 `store.dart` 把 `SPEAKER_00` 当机主，`_autoLabelSpeakers`（`router.dart` `if (s.isUser) continue`）整簇跳过。修：手机路一律写 `is_user=0`；`is_user` 列权成（`SPEAKER_00` 约定只在列 NULL 时兜底，DB 迁移一次性回填），把机主声纹（`voiceprint/owner.json`）穿进后端，标名时余弦 ≥ matchThreshold(0.85) 的簇才算机主、绝不并入人物库；无机主声纹则无人是机主。其余说话人照 Q 的阈值比对声纹、自动标名或给「可能是」。`d62bdd57f9`。
- **D-B7b-2**：总管问「说过看牙医的事吗」答没找到。总管 `search_conversations` 工具只按标题关键词，未命名对话搜不到；聊天路 `device_tool_catalog` 又无对话搜索工具。修：agent 的 `search_conversations` 改走 Q 语义索引（标题+转写，无向量退回关键词），新增 `search_conversation_chunks`；聊天 `/v2/messages` 常备并端侧运行这些 server 工具。`67fa1efa5a`。
- **D-B7b-5 + 原声占用**：「此手机」路对话无原声（`audio_files=[]`）；「小蜗云端」路原声是未压缩 PCM（1.92 MB/min），和 WAL 存两份。修：sync 路把解码原声存成 WAL-framed Opus（~0.105 MB/min，约 18×）；on-device 路 `from-segments` 传 WAL 路径，后端引用不复制（app 仍按 7/30 天保留，WAL 删除后该路自然无原声）。保留规则不变，原声不上传。`4b6118686f`。
- **D-B7b-3**：应用解码每日总结报 `FormatException: Missing required field: list item`（logcat 29 次）。旧 buildDailySummary 把 highlights 等存成字符串列表，生成的解码器只接受对象列表。修：解码前把存量字符串列表行强制成对象形状，新行原样通过。`62a03cf9a9`。
- **D-B7b-4**：接口删对话后首页还显示。核实：界面内删除 `deleteConversationsWithUndo → provider.deleteConversationLocally`（移除行 + notifyListeners）首页即刷；B7b 走的是 REST DELETE，app 缓存未收到通知。界面删会刷，按 brief 只写报告不改。
- **D-B7-6**：一条录音切多段。照上游 omi 规则：录音按起止时间找前后 ±120 s 内已有对话并入（最新优先、最近边界优先；已删/v3_derived 不并），找不到才新建；SYNC + 端上两条路由都走，用 WAL 录音时间；并入后整段重做原声/索引/分离/标名/标题/总结，批内一次；已有对话不改。`6ea4128e82`。

**真机复测由后续阶段补上**：方法与通道数字见 `runs/Q3/report.md`。

**通道数字**（Q2 最终 HEAD）：**L1** Dart 全量 11952 过 / 10 skip / 4 败（4 败全 objectbox known-red，失败集同 Q）；**L4** 端侧后端 `dart test` 242 过（Q 237 + 新 5）；**L2** fork lane 11231 过 / 10 skip / 4 败（仅 objectbox）；应用侧新增：`conversation_search_projection_decode_test`（+2）、`model_bootstrap_test`（+1）、`global_search_semantic_hint_q2_test`（+1）、搜索页 25 过、`flutter analyze` 相关区无新问题。已推送 `feature/recall-speakers-recap`（HEAD `16d4a5140d`），PR #22 正文更新、未合并。真机复测由后续阶段补上（方法见 `runs/Q2/report.md`）。

### 10.26 B7c 在真机发现的问题（Q4 阶段落实）

B7c 在两台手机复测 PR #22 head `087c98e6e3`（`runs/B7c/report.md`，证据 `evidence/real-device-b7c/`）。通过的：无机主声纹时没人被当成机主、云端起名/自动标名/`voice-matches`、每日总结解码、界面删后首页即刷、「此手机」引用 WAL 原声。以下没过，Q4 逐条核实并修（分支 `feature/recall-speakers-recap`）。

- **D-B7c-1**（高）：真机 WAL 名 `..._<epoch>.<micro>.bin`，`walRecordingStart` 正则只认整数秒 → 取不到录音时间，合并永不触发。修：正则接受可选 `.<micro>` 尾。`4cd45282d0`
- **D-B7c-2**（高）：from-segments 第二段走 `appendSegments` 不扩起止，`finished_at` 恒为首段 start+60 s。修：并入后按 `mergedBounds` 扩起止（仅当客户端给了真实 started_at）。`4cd45282d0`
- **D-B7c-3**（中）：云路原声退 PCM。B7c 疑缺 libopus，实为 opus_dart 的 per-isolate `late final opus` 被后端在共享 isolate 二次 `initOpus` → `LateInitializationError` 被 `catch` 吞。修：`_ensureOpusInitialized` 先 `getOpusVersion()` 探活，已初始化就跳过。`3c9ef421cc`
- **D-B7c-4**（高）：此手机路无说话人分离。根因同 D-B7c-3（WAL 引用在共享 isolate 内联解码同样双 init 抛错解出空 PCM）。修：幂等 init 后 `codec='wal'` 引用解出真实音频。`3c9ef421cc`
- **D-B7c-5**（中）：聊天一直转圈、答「没完全理解」。修：`parseToolCall` 接受平铺参数（真机模型把 query 放 tool 旁）；`search_conversations` 回命中转写行让模型可指认内容。**碰了 `device_tools.dart`**（PR #15 同改此路径，改动加性）。`8cc80b43a9`
- **C5**（高）：按意思搜排前不对。新根因：真机 ASR 把一整条融成单个长 segment，`chunk()` 作成单个稀释 chunk，主导话题盖过目标。修：超 480 字单段按标点切多块各成向量。`9a23351d6d`
- **C7**（中）：有大模型时每日总结空。根因：`_extractJsonObject` 取 first-{..last-}，多对象时非法 JSON → 静默退标题分支。修：扫平衡 `{…}` 选 recap 键最多者。另记独立缺陷：激活写 `account['model']` 而 `ProviderAccount` 只读 `selectedModels`，本阶段只记录不改。`9a23351d6d`
- **D-B7c-6**（低）：此手机静音出 `The.`/`I.` 分段且重复、时间重叠。重复/重叠真因是拼接：多 60 s WAL 各 0 基 from-segments 上传，追加无偏移。修：追加前按已有 `last.end` 偏移。`The.` 幻觉属门槛/规则问题（机主决定不动），只写报告。`67fafff529`

**真机复测方法**见 `runs/Q4/report.md`「给真机复测的方法」。

**通道数字**（最终 HEAD）：**L4** 端侧后端 `dart test --concurrency=4` **269 过**（Q3 257 + 新 12）；后端 `dart analyze` 仅 1 info（`db.dart:244` 既有，非本轮）。应用侧对比见 `runs/Q4/report.md`，含新增 `daily_summary_repair_test` 等。已推送 `feature/recall-speakers-recap`，PR #22 正文更新、未合并。真机复测由后续阶段补上。

### 10.27 B7d 在真机发现的问题（Q5 阶段落实）

B7d 在两台手机复测 PR #22 head `f4a5f11e4c`（`runs/B7d/report.md`，证据 `evidence/real-device-b7d/`）。Q4 修的大多过了：合并按真实录音时间、跨 WAL 只成一段、隔 30 秒并、隔 4 分钟分、云端原声 opus、按意思搜、总管搜索、每日总结、首页刷新。以下没过，Q5 逐条核实并修（分支 `feature/recall-speakers-recap`，只改后端 lib + 后端测试，未动 `app/lib` 产品代码）。

- **D-B7d-4**（中）：平板第二轮「小蜗云端」D 段（10:49:22–10:50:12，约 50 秒）没生成对话。**B7d 报告「WAL 已 synced」的描述需补正**：复核证据（`B7d-tablet-final-wals.json`）确认平板录音会话 `b0a8ec79` 在 10:48:44 断流，10:50:31 才开新会话 `320ee3ac`，107 秒空档完整罩住 D 外放窗——**这段音频根本没被录制**，非静音/幻觉阈值判掉，也非上传/处理失败（前后 WAL 全 synced，无 miss/丢弃字段；同一 D 音频在手机「此手机」路录满 55.4 秒并生成对话）。录音空档的 app 内部根因证据里无字段可定位（需录音生命周期 logcat，属真机/产品缺陷，非 PR #22 逻辑）。本阶段不改门槛、不调合并窗口，仅写报告，并给真机复测方法（缩短放音空档或盯住录音会话不断）。
- **D-B7d-2**（低）：手机「此手机」A+B+C 里「今天我把停在楼下那辆自行车…」出现两次。真因是同一 WAL 被重新并入（from-segments 重试 / 对话删后重跑），后端原样追加。修：from-segments 按 WAL 文件记账（`sync_ledger` `wal_file:<path>`），同一文件已并入同一对话就跳过分段与音频引用；对话删后该文件可重新转录。`The.`/`I.` 幻觉属门槛问题，机主决定不动。`d955a5a82f`
- **D-B7d-1**（低）：删对话后 `speaker_cluster_voiceprints` 残留孤儿行。真因两层：① 级联已含清 cluster/speech，更隐蔽的是 ② 孤儿行 `updated_at` 晚于其对话删除时刻——异步 `_autoLabelSpeakers` 在 await voiceprint 期间用户删了对话，之后仍把簇行写回。修：`_autoLabelSpeakers` 每次 `saveClusterPrint` 前重查对话还在否，退则跳过。人物与机主声纹不删。`d955a5a82f`
- **D-B7c-2（剩余）**（低）：平板「此手机」第一轮 A `finished_at` 137.88 s，比分段最大 `end` 138.72 s 早 0.84 s（客户端上报比自身分段短）。修：from-segments 收尾用 `settleFinishedAt` 让 `finished_at >= started_at + max(end)`。`d955a5a82f`

**通道数字**（最终 HEAD）：**L4** 端侧后端 `dart test --concurrency=4` **274 过 / 0 败**（Q4 269 + 新 5，含 D-B7d-2/1、D-B7c-2 的 red→green 测试）；后端 `dart analyze` 仅 1 info（`db.dart:244` 既有）；`l10n` 49 locales/4904 keys ok；pr-preflight 28 检查通过。已推送 `feature/recall-speakers-recap`，PR #22 正文加「B7d 之后（Q5 阶段）」节、未合并。真机复测由后续阶段补上，方法见 `runs/Q5/report.md`「给真机复测的方法」。

### 10.28 机主 2026-12-11 傍晚的决定（I1 合并之后，M5 阶段落实：所有页面点空白都收起键盘）

机主 2026-12-11 傍晚原话：「这四个 PR 合并了」（PR #15、#23、#22、#11 依 I1 阶段合入 `xiaowo-main`），随后又决定「合并后所有页面点空白都收起键盘」。M3 只修了聊天页（`app/lib/pages/chat/page.dart` 的 body `GestureDetector` 加 `behavior: HitTestBehavior.opaque`）；M5 在合并后的 `xiaowo-main` 上开新分支 `fix/keyboard-blank-tap`、新 PR 来做全局改造（工作树 `$XW_ROOT/wt-m5`，不合并、不改别的 PR）。

**改前 / 改后**：改前只有聊天页和引导页点空白收键盘，其余输入页（含 D-B8b-1 的搜索页）点空白键盘不收、焦点留在输入框。改后：在 `MaterialApp.builder`（`app/lib/main.dart`）里给整个 app 套一个 `DismissKeyboardTapArea`（`app/lib/widgets/dismiss_keyboard_tap_area.dart`，`GestureDetector` 包根 Navigator，`behavior: HitTestBehavior.translucent`），点到没有别的东西接的地方（空白、普通文字、空的 ListView 区域）就 `FocusManager.instance.primaryFocus?.unfocus()`，本应用的输入框统一失焦、键盘收起。

- 用 `translucent` 而非 `opaque`：`opaque` 会在命中时止住指针，剥掉全 app 的按钮、滚动、弹窗关闭等点击；`translucent` 只把一次点击加进 gesture arena，永远输给真正处理这次点击的内层目标（按钮、列表项、开关、链接、长按选字），只在内层没有目标（空白）时触发失焦。
- 拖动会胜出 tap，所以滚动/拖动不收键盘；弹窗、底部弹层、日期选择自己的 `ModalBarrier` 挡在前面，点弹窗外面关弹窗不变；M3 聊天页那处 `opaque` 检测器保留、仍先赢，行为不变。
- **不加别的功能**；门槛（`isSilentEnergy`、`isHallucinationShaped`、`isNoiseHallucination`）、合并窗口、下载的网络规则、原声保留规则都不动；ARB 未改。
- **测试**（修前失败、修后通过）：`app/test/widgets/dismiss_keyboard_tap_area_test.dart` 7 例——普通页面点空白失去焦点；搜索页（D-B8b-1）点空白失去焦点；点输入框不失焦；点按钮照常触发；滚动不收键盘；点弹窗外面照旧关弹窗；M3 聊天页的 opaque 检测器照旧工作。`chat_blank_tap_unfocus_test.dart`（M3 的 4 例）照旧通过。

**真机复测由后续阶段补上**：新 PR（base `xiaowo-main`）不合并，真机（K40 / 平板）复测方法见 `runs/M5/report.md`「给真机复测的方法」。M5 **之前的**包里，聊天页以外的页面点空白处键盘仍不收——之后装 M5 的 HEAD 包才会全局收起。

### 10.29 B10 在真机发现的问题（M6 阶段落实：云端合并录音保地点、丢弃段日志、读屏查因）

B10 在合并 PR #24 之后的包上跑 12 个用例（`runs/B10/report.md`，证据 `evidence/real-device-b10/`）。M6 在 `fix/b10-device-findings`（base `xiaowo-main` = `10420e836a`，合并 PR #24 之后）上核实并修，只动端侧后端 `tools/flutter_backend` 的 `lib/src/router.dart`、`lib/src/store.dart` 与后端测试；未改 `app/lib` 产品代码；门槛（`isSilentEnergy`、`isHallucinationShaped`、`isNoiseHallucination`）、×32 增益、合并窗口、下载网络规则、原声保留规则都不动。

- **D-B10-1（中，已修）「小蜗云端」合并录音丢地点**：云端路（`POST /v2/sync-local-files`）把一个跨两个 WAL 的录音并成一个对话后，`geolocation` 变空、详情页没有地点行；「此手机」路同样场景地点还在——缺陷跟着云端路走，不跟设备走。根因三层：① `ConversationStore.upsert` 用 `geolocation=excluded.geolocation` 覆盖，新写的行没地点时把已存的清成 NULL；② `_syncLocalFilesUpload` 的 extend 分支（并入已有对话、放宽起止）重建 `Conversation` 时没带 `geolocation`；③ `_joinConversationForCapture`（按拍摄时间并入邻近对话）重建 `Conversation` 时也没带。修：`upsert` 改成 `geolocation=COALESCE(excluded.geolocation, geolocation)`（新行没地点时保留旧的，兜底任何一处漏带）；extend 分支与 `_joinConversationForCapture` 都带 `existing.geolocation ?? 本上传的地点`（和「此手机」路 `existing ?? geolocation` 同一规则，对话本来没有地点、并进来的有就用并进来的；删除对话时地点照旧随整行删除）。**测试**（修前红、修后绿，`test/conversation_merge_test.dart` 的 `D-B10-1` 组 3 例）：两个带地点的 WAL 并成一段地点仍在；有地点的对话再并进一段没地点的录音地点不变；没地点的对话并进带地点的录音就采用并进来的。

- **D-B10-2（低，查因为主；M6b 补丢弃记录）开关录音后长段被丢**：K40「小蜗云端」+ 蓝牙耳麦，录音开关关/开 3 次、每次外放 45 秒测试音频，只有 1 次出对话。按 `case9-phone-wals.json` 的时间（本地）对：用例 9 外放 A（03:22:24 起 60 秒、59 秒两个 WAL）出了对话 `sync--2f5b5618ee5f91f9`（03:22:24-03:24:22）；第 1 次开关（03:24:54 起 60、2、9 秒三个 WAL）和第 2 次开关（03:26:17 起 60、2、9 秒）都没出对话，也没把 A 的对话往后放宽（虽都在 A 结束后 120 秒内）；第 3 次开关（03:27:39 起 20、42、8 秒）只出了只含头一个 20 秒 WAL 的对话 `sync-7ade921afe6de5e0`（03:27:39-03:27:58），42 秒那个没并进去。
**M6 原判断的改正（M6b）**：M6 用 `case9-phone-convs.json` 说「那两次的 `sync-*` 对话全是 0 段、后端为它们建了空行」，但这文件是**列表接口**结果，列表接口不带 `transcript_segments`，里面 22 条对话全 0 段（连 B10 第二轮确实有内容的 `ondevice-` 对话也是）。所以「0 段」不是证据，也不能说后端为这些 WAL 建了空行。**是哪个判断丢的 WAL，M6 不知道**，B11 用本阶段加的丢弃记录在真机上查。
`_syncLocalFilesUpload` 里四个判断会把一个 WAL 丢掉：转写前 `isSilentEnergy`；转写后 `text.isEmpty`、`hasNoWords`、`isNoiseHallucination`。**四个判断、先后顺序、常数都不改**（`isSilentEnergy`、`isNoiseHallucination` 连同 `isHallucinationShaped` 与门槛数值是机主锁定）。
**M6b 只加证据，不改判断**：①每丢一个 WAL 写一行固定格式后端日志 `[sync-drop] check=<判断> file=<文件名> seconds=<秒数> mean_abs=<数> loudest_second_mean_abs=<数> text_chars=<字数>`，判断名取 `silent_energy`/`empty_text`/`no_words`/`noise_hallucination`，不含转写内容、不含 key；②任务结果（`GET /v2/sync-local-files/{job_id}` payload）加只增不改字段 `skipped_details`（数组，每项同上），旧字段 `skipped_silence` 照旧。属预期软路径（无 mode 变化），照 `fallback-telemetry.md` 第三条，不调 `recordFallback`。旧客户端（`SyncLocalFilesResponse.fromJson` / `GeneratedSyncLocalFilesResultResponse`）只读已声明键、忽略未知键，读含 `skipped_details` 的 payload 不出错。
**B11 真机取法**：logcat `adb logcat | grep sync-drop`（或 `logcat -s flutter | grep sync-drop`；后端跑在 app 进程内、`stderr.writeln` 走 Flutter stdout/stderr，tag 为 `flutter`）；任务结果从本地接口 `GET /v2/sync-local-files/{job_id}`（内嵌后端 loopback 端口）读，字段名 `skipped_details`。

- **读屏入口（查因，判为本来的设计，不改）**：全树 grep 确认 app 里**没有**「读一下屏幕」这个固定 chip——空聊天页的 starter 只有「你能为我做些什么/帮我设定一个目标」（`chatStarterPrompt`），与读屏无关；B10 报告里「空聊天页的『读一下屏幕』chip」系误记。读屏唯一触发是**用户发文字**（如「读一下屏幕」）→ `sendMessageStreamServer` 带 `device_tools`（Android 恒为 `["read_screen","open_accessibility_settings"]`）→ 后端 `_sendChatMessage` 把 `read_screen` 列进工具表（`deviceToolCatalog`，D-B6-2 修复已注册）→ 模型若决定调用则下发 `tool:` 帧 → 设备 `DeviceToolDispatcher` 跑无障碍快照。链路通（`tools/flutter_backend/test/device_tools_test.dart` 的 D-B6-2 用例证明模型声明即可拿到 `read_screen` 并收到返回）。B10 没触发是**模型没决定调用**（大模型未对本机无障碍快照/该问法发工具调用），非 app 逻辑错，故不改代码。**B11 真机怎样测到读屏**：先在本应用的无障碍入口开启小蜗读屏服务，停在一个有可读文字的页面（本应用自己的页面或系统设置页，不用含机主聊天/短信/照片页），发一句明确的「帮我读一下这个屏幕上的内容」，看模型是否下发 `tool: read_screen` 且最终回答描述了屏幕文字；若模型仍不调用，属模型选择问题，记录所用大模型与问法即可。

**通道数字**（M6b 最终 HEAD）：后端 **L4** `dart test --concurrency=4` **295 过 / 0 败**（含 D-B10-1 三条与 D-B10-2 skipped_details 五条 red→green）；后端 `dart analyze` 仅 1 info（`db.dart:248` 既有）；应用 **L6** `flutter analyze` 0 error / 108 issues（均既有）、`l10n.py check` 49 locales / 4830 keys；`production_shell_gate_test` 27 过。真机复测由后续阶段补上。

### 10.30 M8：B11 真机发现的三件事（总管搜索、K40 问小蜗没回复、平板「此手机」不能播放）

B11（证据 `evidence/real-device-b11/`，报告 `runs/B11/report.md`）在 `fix/b10-device-findings`（`e69d322e15`，PR #25 head）的包上跑，报出三件；M8 在 `fix/b11-playback-chat-search`（从 `e69d322e15` 开出）上修，只动 `app/lib/backend/schema/conversation.dart`、`tools/flutter_backend` 的 `lib/src/{router,provider_router,device_tools}.dart` 与测试；门槛（`isSilentEnergy`、`isHallucinationShaped`、`isNoiseHallucination`）、×32 增益、合并窗口、下载网络规则、原声保留规则、识别链各环先后都不动。规划者 2026-12-12 两份说明（`kit/approvals/M8-notes.md`、`M8-notes2.md`）已并入。

- **D-B11-1（总管搜索找不到当天对话；已修，确定性预检索）**：B11 E5 平板问「我之前说过客厅装修的事吗」，答「看来你之前没有提到过」；B10 K40 同型。机主要「问到当天说过的事，总管能找到」。对比 B7d（PR #22 head `2ffb9293b3`，当年通过）与现在：chat 请求的工具集只多了 `read_screen`、`open_accessibility_settings` 两个设备工具（D-B6-2 于 2026-12-10 加进 `deviceToolCatalog`）；`search_conversations` 服务端工具两版都有、系统提示与模型都无别的差别。差别是工具列表变长后，弱的端上大模型对「之前说过…吗」不再发工具调用（B10/B11 的 SSE 只见 `/v2/messages`，没有 `{"tool":...}` 帧）。**修法**：不再依赖模型选择——`device_tools.dart` 加纯函数 `looksLikeRecallQuestion(text)`（「之前说/提过/说过/记不记得/did i」等），`_sendChatMessage` 命中的问题**确定性先跑** `search_conversation_chunks`，把命中片段塞进 system 提示的「可能相关的历史对话片段」，答案不再取决于模型是否调用工具。工具仍保留。**测试**（修前红、修后绿，`test/device_tools_test.dart`）：`v2/messages pre-fetches conversations for a recall question (D-B11-1)`（模型不回工具、只答自然语言，但 system 已含命中片段）、`an ordinary question is not treated as recall`。**objectbox 一侧**（brief 要求）：`objectbox-model.json` 是 gitignore，每次 `build_runner` 重新随机生成实体 UID，升级机的旧目录 UID 与新包对不上→`openObjectBoxVectorIndex` 只能退化 cosine。**修法选「只删向量库自己的目录再试一次」**（不回到已发出的旧 UID——那需要把 model json 入库、属另一次构建流程决定）：`isObjectBoxUidMismatch`（仅匹配 `does not match existing UID`，磁盘/原生库错误绝不删）触发时只删 `getApplicationSupportDirectory()/objectbox`（是 `omi_local.db` 的兄弟目录），重开空库。**旧对话补回索引的代码**：记忆向量由 `KnowledgeStore._indexSearch`（`knowledge.dart:233`）在 `index.count==0` 时调 `_rebuildIndex`，从 SQLite `memories.embedding` 的 JSON 列重建；**对话搜索**（总管用的 `search_conversations`/`search_conversation_chunks`）根本不走 ObjectBox，走纯 SQLite 的 `ConversationSemanticIndex`（`semantic_index.dart`）——它的向量存在 `conversation_chunks.embedding`，删 objectbox 不影响，语义不可用时 `_semanticConversationChunks` 退 keyword。**测试**：`app/test/local_backend/objectbox_uid_recovery_test.dart`（`isObjectBoxUidMismatch` 判据真/假 + 「删 objectbox 目录不动 omi_local.db」边界，宿主可跑、不需原生库；红→绿）；`test/q_features_test.dart` 的 `an old conversation stays searchable after the objectbox vector store is dropped (S1)`（`Api(db, vectorIndex: null)` 下老对话仍被 keyword 命中——这是「删后旧对话可搜」的守护，非红→绿）。破坏性删库重建本身需真机/原生库，CI 内只守判据与边界。
- **D-B11-3（K40 问小蜗没回复、消息没存下；已修，默认超时+失败留痕）**：B11 E4 K40（开读屏）`POST /v2/messages` 两次 200 后长时间无回复，`/v2/messages` 默认会话也没有这两条；`/v1/provider/active?capability=llm` 两台都是 `{"llm":[]}`。看代码：用户消息在 SSE 流开始**前**就 `insertMessage`（`router.dart:_sendChatMessage`），并未丢；缺的是——①`llmTimeout` 读 `llm_timeout_ms`，未设置时返回 null（无超时），上游一挂 `_llm.complete` 永远不返回，整条 SSE 悬着；②`on LlmException` 分支只 `yield error:` 就 `return`，没写 ai 行，回放看到用户问题没有回复，像「从没答过」。空激活链本会立刻回 `provider_required`（app `message_provider.dart` 已渲染成「请先启用语言模型」），故 K40 的长时间无回复是**链非空但某通道悬挂**（时间点与 active 探针不一致，残余不确定，如实记）。**修法**：`provider_router.dart` 的 `llmTimeout` 未设置/非法时**默认 90 秒**（显式 `<=0` 仍表示不超时）；`router.dart` 的 `on LlmException` 分支在 `return` 前**落一条 ai 失败消息**（provider_required→「语言模型未激活…」，其余→「回复生成失败，请稍后重试。」），历史里能看到发生了什么。**测试**（修前红、修后绿）：`test/provider_test.dart` 的 `unset llm_timeout_ms falls back to a default cap instead of no timeout`、`explicit llm_timeout_ms overrides the default and <=0 means no timeout`；`test/chat_test.dart` 的 `v2/messages persists a failed turn so history is not a dangling question`（失败后 GET 有 user+ai 两行、ai 文本非空）。
- **D-B11-2（平板「此手机」录音点播放没反应；已修，缓存往返保留 audio_files）**：B11 E7 平板点播放报 `Audio playback failed … unavailable`，之前**没有任何取音频的请求**——应用自己判的。E2b 那条对话 `ondevice-…1797039468` 是**平板自己**录的（`source: phone`，`audio_files` id `local-ondevice-…_1797039468`，`duration 140.56`，仅出现在平板证据里），WAL 都在平板。根因：端上发布与对话缓存都经 `ServerConversation.toJson()`→`fromJson()` 往返，而 `toJson` **整段漏了 `audio_files`/`conversation_audio`**，重开的对话 `hasAudio()==false`，`conversation_bottom_bar.dart` 的 `_loadPlayback` 命中 `if (!conversation.hasAudio()) { …unavailable; return; }` 就提前判死，根本不去问后端 `/v1/sync/audio/<id>/urls`（后端持有这份录音，能返回 dense 工件）。`refreshConversation` 对 `ondevice-` id 又直接跳过，不会补回。**修法**：`toJson` 带上 `'audio_files'`（`audioFile.toGenerated().toJson()`，`fromJson` 第 649 行本就读它；只需 audio_files——播放的 dense spans 来自 `/urls` 响应，不来自缓存对象）。底部栏那道 gate 不动，避免把「真没音频」也改成多跑一次请求（会破坏既有 phone-only 不可用断言）。原声保留规则不改。**测试**（修前红、修后绿）：`test/unit/conversation_cache_roundtrip_test.dart` 的 `audio_files survive the cache round trip so a reopened conversation still plays (D-B11-2)`。**下一次真机**：平板上打开 E2b 那条此手机对话点播放，logcat 应出现 `/v1/sync/audio/<id>/urls` GET 然后出声；转录前 ~37s 走服务端工件可 seek。

**通道数字**（M8 HEAD）：后端 **L4** `dart test --concurrency=4` **301 过 / 0 败**；后端 `dart analyze lib` 仅 1 info（`db.dart:248` 既有）；`l10n.py check` 49 locales / 4830 keys。真机复测由后续阶段补上。

### 10.31 M8b：WAL 同步的识别链每环留记录（切 D-B10-2）

M8 之后，规划者按 M8b brief 让执行者给「小蜗云端」同步这条路（`_syncLocalFilesUpload` → `_RoutingStt`）加识别调用记录，B12 在真机上能按 WAL 文件查到 D-B10-2 到底是哪个引擎答空、是报错还是真空（M7 已证明不是音频/门槛误判，主机同模型 27/27 都出字）。只加记录、不改行为：识别链各环先后、四个丢段判断（`isSilentEnergy`、空转写、`hasNoWords`、`isNoiseHallucination` 连同 `isHallucinationShaped`）与常数、×32 增益、合并窗口、下载网络规则、原声保留规则都不动。不调 `recordFallback`——这是预期软路径。记录不写转写内容、不写 key。

- **记录形状**：`SttCallRecord`（`tools/flutter_backend/lib/src/provider_surfaces.dart`）：`file`、`route=cloud`、`engine`（provider catalog 卡 id，如 `local-sensevoice`）、`seconds`（16 kHz mono PCM16 整秒）、`ms`（该环耗时）、`result`（`text`/`empty`/`error`）、`chars`（只数字数，绝无转写文本）、`error_type`、`error_message`（前 200 字）。`SttEngineParams` 接口让 SenseVoice 面报它实际用的参数（`language=-`自动检测、`use_itn=true`）。
- **落点**：`_RoutingStt.transcribePcm`/`transcribeMultipart` 每环成功（按字数分 `text`/`empty`）或抛错（记类型+消息）各记一条；`sttSurfaceWithLog()` 暴露一条往 sink 上报的链（其余路由保持默认 `_noopSttLog`，无额外开销）。`_syncLocalFilesUpload` 用这条带日志的链，每条记录套当前 WAL 文件名；既 `stderr.writeln('[stt-call] …')`（B12 `adb logcat` grep `stt-call`），也按文件序收进任务结果新增的 `stt_calls` 字段（`GET /v2/sync-local-files/{job_id}` 可读，`tools/flutter_backend/lib/src/router.dart`）。字段只增不改，旧客户端读已知字段不受影响——响应无 additionalProperties schema、客户端 `_readField` 宽容（见 M8b 报告）。
- **测试**（`test/sync_local_files_test.dart` 新增 `M8b stt_calls records every recognizer hop` 组）：真实 provider 链一个 WAL 一条记录；空文本记 `empty`、抛错记 `error`+错误类名；一环抛错、下一环答出时两环各一条；记录无转写文本。红→绿做法：临时回退记录逻辑后这些断言全红，恢复后全绿。
- **此手机那条路**：phone-mic（`OnDeviceLiveProvider`/`transcribePhoneMicWav`）的识别记录本阶段**未做**（剩余时间不够，规划者 M8b-notes 第 2 条），B12 只能从云端同步路的 `stt_calls` 诊断 D-B10-2。
- **B12 怎么取（M9 改正）**：云端同步路——logcat `adb -s <serial> logcat | grep 'stt-call'`（per-hop）；或 `GET /v2/sync-local-files/<job_id>` 的 `stt_calls` 字段（每 WAL 每环一条，带 `file`/`engine`/`seconds`/`ms`/`result`/`chars`）。此手机路无记录，照实记。**B12 实测：logcat 一行 `[stt-call]`/`[sync-drop]` 也没读到**（`B12-phone-logcat-f3.txt`、`B12-tablet-logcat-f2.txt`、`B12-phone-cold1-logcat.txt` 各 0 条；全量 logcat 里也没有）。**可靠的来源只有任务结果** `GET /v2/sync-local-files/<job_id>` 的 `stt_calls`（M8b）与 `skipped_details`（M6b）。要不要让这两行进 logcat：**不用**——debug 包 Flutter 的 `stderr.writeln` 是否落进 `adb logcat` 的 `flutter` tag 取决于引擎/构建，M6b/M8b 的推断（同路 `stderr` 可见）在真机上没成立；任务结果字段是稳定、可机器读的来源，转写记录只按 WAL 取（后端与 app 同进程），不需要靠 grep 平台日志。若将来要在 logcat 里看到，应改用 Flutter 的 `debugPrint`（稳定写 `flutter` tag）而非 `dart:io` 的 `stderr.writeln`；这会动记录落点行为，M9 不做，只在这里写清。
- **通道数字**（M8b HEAD `82d45ec66f`）：后端 **L4** `dart test --concurrency=4` **304 过 / 0 败**；后端 `dart analyze lib` 仅 1 info（`db.dart:248` 既有）。

### 10.32 M9：改 B12 真机发现的两件事（重启后播放、搜索提示）

- **D-B12-1（平板此手机对话重启后不能播放）**：`ConverationDetailProvider.refreshConversation` 对 `ondevice-` id 提前 `return false`（`conversation_detail_provider.dart`），不读详情。列表投影不带 `audio_files`，故重启后从列表载入的对象 `hasAudio()==false`，底部栏 `conversation_bottom_bar._loadPlayback` 命中 `!hasAudio()` 提前 `unavailable`（B12 F2，重启后开失败、不重启开成功）。**修**：去掉该早退，ondevice 也走普通详情读（本地后端 `GET /v1/conversations/{id}` 的详情**带** `audio_files`/`conversation_audio`）；无保留音频的行详情读仍返回空 `audio_files`，照旧不可播放。**选详情读补取而非列表带全量**：列表 50 行每行带音频数组会让列表响应大数倍（音频只怕每次打开时读一次），且底部栏本来就要 `/urls`，详情读只补一次缓存对象。测试：`app/test/unit/conversation_detail_open_intent_test.dart` 两条（ondevice 重开详情读并得到可播放音频、无捕获仍不可播）；`app/test/widgets/conversation_local_playback_test.dart` 两条（详情读后底部栏出播放可听、无捕获仍 Audio Unavailable）。红→绿：临时恢复 ondevice 早退后红。
- **D-B12-4（总管搜索一直「部分结果无法加载」）**：`app` 的 `searchMemories`（`backend/http/api/search.dart`）强制解 `GeneratedProductMemorySearchResponse`（`archive_default_visible`/`global_read_gate`/`policy`/`rollout` 各嵌套结构 + per-item `access_reason`/`memory_id`/`tier`… 共 30+ 必需字段），而本仓库内嵌后端 `tools/flutter_backend` 的 `/memory/search` 只回 `{items:[{id,content}], query}`——解码抛 `FormatException`，`searchMemories` 整类失败，`_run` 把 `partial=true`，于是「记忆」关键字失败使搜索页显示「部分结果无法加载」，尽管对话结果都搜到了。**修**：宽容解码——有完整产品信封（外包解析成功）用 `memory_id`；否则读 `items[].id`；都无则空列表。测试：`app/test/unit/search_api_result_test.dart` 三条（本地最小体、产品信封、空体）；`global_search_memory_*` 仍过。
- **识别链（D-B10-2）/读屏**：`kit/approvals/M9-notes*.md` 没有机主的决定，按 RULES 第 4、5 节**不动**识别链、不修读屏，只记录现状。
- **M8b §10.31 的 logcat 取法改正**：B12 真机三份 logcat 里 `[stt-call]`/`[sync-drop]` 全是 0 条；可靠来源是任务结果 `stt_calls`/`skipped_details`（见上面 §10.31 边注）。
