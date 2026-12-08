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
| `backend-go/`（上游同步带进来的 Go 服务） | 不在已决删除清单里。本轮不跑、不删，列为待决。 |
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

Flutter 由 mise 管理，本轮用它当前的 3.50.2（Dart 3.14.2）。仓库钩子和 CI 钉 3.44.5，但 3.44.5 带的 Dart 3.12.2 解不了 fork 的 `pubspec.lock`（要求 Dart ≥3.13）。提交用 `xw-commit`：先用 3.50.2 的 `dart format --line-length 120` 格式化暂存的 `app/` Dart 文件，再用钩子自带的 `OMI_SKIP_DART_FORMAT=1` 提交。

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
| P0 | Claude Code | 核对 mise 的 Flutter 3.50.2，建两个工作树，装依赖，记设备基线 | — |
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

1. 原声保留天数：App 新装默认 7 天（`LocalAudioRetention.defaultDays`），端侧后端 30 天（`conversationAudioRetention`），需求文档写 1 小时到 7 天。
2. 手机麦克风批次通路（`POST /v2/sync-local-files`）不写 `conversation_audio`，手机单机会话可能无法「再听一遍」。D5 给出真机结论。
3. `backend-go/`、`backend/` 里的非测试残留代码及 `backend-go-checks.yml` 是否整体删除。
4. fork 的 GitHub 移动端检查全红（PR #9 七项失败），本轮不修 CI。
5. Flutter 版本冲突：仓库钩子和 CI 钉 3.44.5（Dart 3.12.2），fork 的 `pubspec.lock` 要 Dart ≥3.13。本机用 mise 的 3.50.2。是否改钉的版本待定。

## 10. 结果

（Z 阶段填写）
