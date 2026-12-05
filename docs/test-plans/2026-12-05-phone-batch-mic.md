# 手机麦克风泵入挂坠批次管线 · 真机实测（2026-12-05）

适用分支：`phone-batch-mic`（提交 `cf9168411f`）
对应前序：`docs/test-plans/2026-12-04-on-device-agent-capabilities.md`

## 1. 范围

本轮验证提交 `cf9168411f feat(capture): phone mic as a frame pump into the pendant batch pipeline`。
该提交让手机麦克风充当"帧泵"，把 PCM16 帧编码成 Opus 后直接写进挂坠（pendant）批次通路
（`MobileStandardBatch` + WAL），再由内嵌后端 `POST /v2/sync-local-files` 解码、转写、落成会话。
本轮目标是端到端确认这条链路在真机可用，并记录缺陷。

本轮**不在范围内**：挂坠硬件本身（BLE 传输、固件）、云端后端、iOS。

## 2. 环境

| 载体 | 标识 | 说明 |
|---|---|---|
| phone（K40） | `${PHONE_USB_SERIAL}` | MIUI Android 13，USB 接在 `${USB_HOST}` |
| tablet（Pad 2 Pro） | `${TABLET_USB_SERIAL}` | Android 16（HyperOS），USB |
| build/dev host | `${USB_HOST}`（`${USB_HOST_USER}`） | Linux，同时接两台设备；构建 + adb 驱动 |

构建（在 `${USB_HOST}` 的工作树里）：

```
flutter build apk --debug --flavor dev \
  --dart-define=OMI_LOCAL_FORK=true \
  --dart-define=OMI_EMBEDDED_BACKEND=true \
  --dart-define=OMI_APP_PROFILE=local_dev \
  --dart-define=OMI_GIT_SHA=cf9168411f415a655360a118d6bb327e09ea5d99 \
  --dart-define=OMI_GIT_DIRTY=false \
  --dart-define=OMI_BUILD_NUMBER=local
```

APK：`build/app/outputs/flutter-apk/app-dev-debug.apk`，sha256
`6ffa3a4d4cee156146741b56d0e2d0954ddf244ab6c83ab028bdd2d3a0c9f30d`（300,189,902 字节，Gradle `assembleDevDebug` 87.2 s）。
体验包 `com.friend.ios.dev`，应用数据保留安装（不卸载、不清数据）。

内嵌后端：每个进程随机端口，启动日志 `main: embedded local backend at http://127.0.0.1:<port>/`。
测试通过 `adb forward tcp:<port> tcp:<port>` 从宿主机访问。**端口随 FlutterEngine 重建而变化**
（见缺陷 F7），测试脚本必须每次从 logcat 重读。

测试素材：`speech_zh16k.wav`（16 kHz 单声道，一段中文会议通知，约 33 s），推入设备 MediaStore 作 `phone_mic_test.wav`，
用系统媒体查看器外放，由麦克风拾取。手机端媒体音量须设到 `0..150` 刻度的高位
（`cmd media_session volume --stream 3 --set 100`；默认 12 等于几乎无声）。

## 3. 结果

### 3.1 K40（Android 13）主链路

| 用例 | 结果 | 证据 | 说明 |
|---|---|---|---|
| 安装保留数据 | Pass | — | `adb install -r` 覆盖安装，原有会话/模型/偏好均在。 |
| 开关出现 | Pass | `k40-toggle.png` | 「录音与转录」页出现 `Phone Mic Recording` 开关（默认关）。 |
| 权限拒绝回弹 | Pass | `k40-permission-deny.png` | 拒绝麦克风后开关弹回 `checked=false`。 |
| 授权后启动 | Pass | `k40-fgs.png`、logcat | 开关 `checked=true`；`PhoneMic.Controller: starting mode=stream`；`PhoneMic: start: minBuf=1280 chosen=10240 chunk=2560`；前台服务 id 2002、channel `omi_phone_mic_channel`。 |
| WAL 落盘 | Pass | `d72f45e1-speech2.log` | `LocalWalSync: Added external WAL omimobilebatch…opus_fs320_16000_1_fs320_<epoch>.bin`，`wals.json` 里有对应行。 |
| 录音中上传 | Pass | logcat | 封口后 `POST /v2/sync-local-files` 返回 `202`；轮询 `GET /v2/sync-local-files/<job>` 返回 `completed`。 |
| 语音 → 完整转写 | Pass | 会话 `sync--27cf7c05ccd3a4a1` | 23.84 s，文本「小窝真机测试现在是手机麦克风录音测试，今天下午3点在会议室开会，请带上笔记本电脑和充电器，测试结束，谢谢。。」（末尾重复句号来自录音尾部静音幻觉，见 F3）。 |
| 详情页渲染转写 | Pass | `k40-detail.png` | 「今天 13:51 · 23秒」，说话人「您」，逐段文本。 |
| 停止 | Pass | `d72f45e1-speech2.log` | 关闭开关 → `fg-service: 0`，最后一个 WAL 被封口并上传。 |
| 后台 + 熄屏存活 | Pass | `d72f45e1-long1.log` | 开关开 → HOME → `KEYCODE_SLEEP`；t≈28 s 检查仍 `fg-service: 3`、`screen: Asleep`；WAL 持续增长。 |
| 2 分钟租约到期后继续 | Pass | 同上 + `wals.json` | 后台期间租约（`_authorizedAt` 2 min）到期，泵自行重新授权；t≈122 s 后仍继续写入（文件 `…3748.507554`、`…3758.68323` 等）。 |
| 重启自恢复 | Pass | `d72f45e1-restart1.log` | 开关开后 `am force-stop` → `am start`；8 s 内 `PhoneMic.Controller: starting`、AudioRecord 会话 497、新 WAL 持续增长；UI 开关仍 `checked=true`。 |
| 停止后无残留 | Pass | `d72f45e1-restart1.log` | 关闭开关 → `fg-service: 0`，AudioRecord `stop mSessionID=497`。 |

### 3.2 Pad 2 Pro（Android 16）

| 用例 | 结果 | 证据 | 说明 |
|---|---|---|---|
| 无 ASR 通道 → 明确失败 | Pass | 任务 `sync-88246bd1…` | `failed_segments: 1`，错误 `SttException: no usable STT channel: SttException: on-device whisper model not downloaded (设备上未找到 Whisper 模型，请在 转录设置 里下载)`。WAL 仍标记 `synced`，见 F4。 |
| 激活 SenseVoice | Pass | 设备目录 `files/models/asr/{model.int8.onnx,tokens.txt}` | 在「供应商卡片 → 本地模型 → 语音转文字」选 SenseVoice，点「保存」触发下载（239,233,841 + 315,894 字节）。后端 `/v1/provider/active?capability=asr` 变为 `["local-stt","local-sensevoice"]`，路由 primary `local-sensevoice`。 |
| 语音链路（重放真实语音） | Pass | 会话 `sync-6e766074ea460a27` | 把 K40 录到的同一段 24 s 语音 WAL 重放进 Pad 后端：`successful_segments: 1`，转写与 K40 逐字一致（23.84 s，`lang zh`，2.07 s 完成）。证明 Pad 的解码 + SenseVoice 路径正常。 |
| 外放 → 麦克风（端到端） | **环境阻塞** | `pad_sv` 轮 | 录音全是 −46 dBFS 噪声；扬声器无输出。根因是构建机上一个自 00:20 起运行的 `scrcpy --no-audio-playback --audio-codec=aac --record=…` 会话在 Pad 上持有 `AUDIO_SOURCE_REMOTE_SUBMIX` 采集，Android 把媒体输出改道到 remote submix（`AudioHardening background playback would be muted`、`STREAM_MUSIC Devices: remote_submix`）。属测试环境占用，非产品缺陷；未终止他人录制会话。 |

## 4. 缺陷清单

按严重度排列。F7/F8 为本轮新发现，其余为已知或首次记录。

### F1 开关文案未本地化 · 低
`Phone Mic Recording` 在全部 49 个 locale 的 arb 里都是英文（`app/lib/l10n/app_zh.arb:5066` 仅键存在）。
中文界面下直接显示英文标签。建议按项目 l10n 流程用 `scripts/l10n.py` 补齐。

### F2 前台服务通知品牌不一致 · 低
`PhoneMicForegroundService.kt` 硬编码英文 `Omi Phone Recording` / `Recording in progress`，
与「小蜗」品牌及 `omi_phone_mic_channel` 之外的既有中文文案不一致。

### F3 静音段幻觉会话 · 中
静音时 VAD 偶发误判 → 文件在 2 s 后封口 → SenseVoice 在噪声上幻觉出 `Yeah.`、`The.`、`.`、`。`、「我。」
等 1 段会话。K40 两轮中共 9 个 `phone` 会话里 7 个是这类噪声。
若长时间开启，首页会被这类会话刷屏。建议：封口前加最短有效语音门槛（例如累计语音帧 < 0.5 s 直接丢弃），
或在后端对空/极短音频跳过 STT。

### F4 无可用 ASR 时 WAL 仍标 `synced` · 中
任务 `failed_segments: 1` 但 WAL 行 `status: synced`，客户端不重试，音频静默留在设备上且永不再转写。
建议：失败时置 `failed`/可重试状态，或在 UI 暴露"未转写"。

### F5 供应商卡片「下载模型」在「保存」前丢弃未保存选择 · 低（既有页面）
在供应商卡片页先点「下载模型」再点「保存」，未保存的本地引擎选择会丢。
`provider_cards_page.dart` 的下载按钮走 `_bootstrapModels`，完成后 `await _load()` 用已持久化的
settings 覆盖 `_draft`，未保存的路由改动随之丢失。

### F6 手机来源会话在首页长期「正在转录…」 · 中
同步处理器生成的会话 `title: null`、无 overview、无 `home_step`，首页 `awaitingHomeTranscript`
兜底判定为"仍在转录"，卡片一直显示「正在转录… / 耗时比平时更长」，直到用户点开一次。
详情页的「摘要」也需手动「重试」（管线不自动跑）。会话有转写、只是列表态缺失。
建议：同步处理器给会话写入 `home_step: ready`（或等价终态），或让首页把 `source == phone` 视为已就绪。

### F7 每次上传阻塞主 isolate → 丢音（约等于上传时长） · **高**
根因链：
1. `POST /v2/sync-local-files` 在 shelf 请求处理器里同步 `await _stt.transcribePcm(...)`（`router.dart:1510`）。
2. `SenseVoiceSttSurface._transcribe` 直接调 `recognizer.decode(stream)`，**没有** `Isolate.run`
   （`app/lib/local_backend/sensevoice_stt_surface.dart:54`；同文件其它端侧表面与 diar/TTS/voiceprint 都用 `Isolate.run`）。
3. 该 shelf 服务运行在 UI 主 isolate 上（`LocalBackendServer.start` 由 `EmbeddedLocalBackend.start`
   在主 isolate `await`），因此 STT 期间主 isolate 被占满。
4. 平台通道积压：恢复瞬间帧一次性涌入，`MobileStandardBatch.route()` 的 VAD 队列到 32 上限即
   `_ready=false; buffer.seal()`，随后 `_initialize()` 完成前的帧被 `!eligible` 拒收丢弃。

长录证据（`d72f45e1-long1.log` + `wals.json`）：14:54:28 起每段上传耗时 6.6 s / 9.9 s / 3.8 s，
对应丢音 ≈5 s（14:54:30→35.3）、≈9 s（14:55:49.5→58.7）、≈3 s（14:56:30.8→34.0），
丢音区间与 POST 结束时刻逐一吻合。

隔离实验（`d72f45e1-pause1.log`）：片头播放中把主 isolate 挂起 7 s，恢复瞬间产生 0.7/0.7/4.9 s
三个碎文件，片中段语音整体缺失（转写「小窝真机测试现在是手机麦克风。」→「和充电。」→「测试结束，谢谢。」），
与长录的上传阻塞签名完全一致。**结论：只要主 isolate 被占，就会丢音。**

建议修复（任一即可显著缓解，组合最稳）：
- `SenseVoiceSttSurface` 用 `Isolate.run` 或在专用 isolate 上跑 `decode`（与同文件其它表面一致）；
- 同步上传处理器把解码/转写移到工作 isolate，shelf 只做 I/O；
- `MobileStandardBatch` 在 `_ready=false` 期间缓存而非丢帧，或提高 VAD 队列上限并背压平台通道。

### F8 内嵌后端端口随 FlutterEngine 重建变化，旧端口留下"僵尸监听" · 低（测试可观测性）
K40 在 14:45 Activity 重建后，同一进程出现第二个 FlutterEngine + 新主 isolate，
内嵌后端改绑新端口 `39149`（原 `37449` 仍在 `127.0.0.1:37449` 监听，Recv-Q 持续增长但永不 accept，
其 isolate `livePorts=0`）。应用自身指向新端口、功能正常；但任何按旧端口探测的工具都会误判为
"后端不再接受连接"。建议（可选）：应用退出/引擎销毁时 `server.close()`（`LocalBackendServer.close` 已实现，但
`EmbeddedLocalBackend` 未在引擎销毁时调用），或在日志里明确打印"old listener closed"。

## 5. 未验证项

- **Pad 端到端外放→麦克风**：被外部 scrcpy 会话占用音频路由挡住（见 3.2）。解除占用后台面应与 K40 一致；
  本轮以"重放真实语音"间接验证了 Pad 的解码 + SenseVoice 路径。
- **长录 > 4 分钟**：本轮最长约 3.7 分钟（含一次租约到期）；更长时间的 WAL 轮转、磁盘上限、内存增长未测。
- **真实人声**：全部语音来自 MediaStore 外放回放，未用真人靠近麦克风说话；噪声底、齿音、远场未覆盖。
- **多会话并发**：同一时刻既有泵在录、又有其它录音（如挂坠 BLE）时的优先级与混音未测。
- **低电量 / 省电模式**：MIUI 省电策略对前台服务与 AudioRecord 的影响未测。
- **iOS / 桌面**：不在范围。

## 6. 证据

远程工作目录 `${USB_HOST}:/tmp/phone-batch-mic/`（脚本、截图、日志均在远端）：

| 文件 | 内容 |
|---|---|
| `run/d72f45e1-speech1.log`、`speech2.log` | K40 语音轮（音量修复前/后） |
| `run/d72f45e1-long1.log` | K40 长录：后台 + 熄屏 + 租约到期 |
| `run/d72f45e1-pause1.log` | 主 isolate 挂起 7 s 的丢音对照实验 |
| `run/d72f45e1-restart1.log` | 重启自恢复 |
| `run/0db106a92022-pad-*.log` | Pad 各轮 |
| `run/pad-audio.txt` | Pad 音频服务转储（remote_submix 占用证据） |
| `wal/k40-speech2-24s.{bin,ogg,pcm,wav}` | 从设备取回的 WAL 与解码音频 |
| `shots/*.png` | 各页面截图 |

测试脚本（可复用）：`speech_test.sh`、`longrun_test.sh`、`pad_speech.sh`、`restart_resume.sh`、
`pause_dropout.sh`、`conv_detail.sh`、`wals_map.py`、`wal_probe.sh`、`upload_probe.sh`、`vmq.py`。

## 7. 结论

手机麦克风泵入挂坠批次管线在 K40 上端到端可用：开关、权限、前台服务、WAL、上传、解码、
SenseVoice 转写、详情页渲染、后台熄屏存活、租约到期续采、重启自恢复全部通过。
Pad 的解码 + 转写路径同样通过（重放验证）。

需要优先修的是 **F7（上传阻塞主 isolate 导致丢音）**——它直接造成录音内容缺失，是唯一影响正确性的缺陷。
F3/F4/F6 影响可用性与用户信任，建议同批处理；F1/F2/F5/F8 为文案与可观测性打磨。
