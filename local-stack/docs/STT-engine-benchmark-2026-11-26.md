# STT 三引擎横向对比 · 音频测试资料

- 日期：2026-11-26
- 语料（`ux-audit-20261116/audio-inject/`，合成，人声 + 背景噪声）：
  - `t1_single.wav` 5.7s：Huihui 女声「豆包你好，我想问一下，明天出门需要带伞吗？」
  - `t2_noise.wav` 15s：布朗噪声（峰值约 10% 满幅，模拟室内背景噪）
  - `t3_dual_a.wav` 5.4s：Huihui「今天晚上我们吃什么比较好呢，你给我个建议。」
  - `t3_dual_b.wav` 5.4s：Kangkang 男声「对了，明天早上七点半记得提醒我起床，别迟到。」
  - `t3_dual_mix.wav` 4.9s：**全程完全重叠**（0.6/0.6 混音）的 AB 两人
- 识别模型全部本地（无云端 STT）：sherpa SenseVoice / FunASR-Nano / pyannote+3dspeaker
- 口径：合成干净人声，是**能力上限**；重叠混音与噪声是刻意的最严压力用例

## 被测引擎

| 引擎 | 路径 | 识别模型 | 本仓实现 |
|---|---|---|---|
| A 远程 Omi Python 后端 | `http://127.0.0.1:8100/v1/stt/transcribe`（ssh 隧道→hx-ARB33P） | FunASR-Nano | `omi_harness.sh` |
| B 本地已适配 Flutter 后端 | `http://127.0.0.1:8120/v1/stt/transcribe` | 本地 FunASR-Nano worker（`:8200`），经 `flutter_backend` 转发 | `tools/flutter_backend`（Dart 复刻） |
| C 本项目原适配方案 | `SherpaAsrProvider` / `LocalDiarization` / `SherpaVoiceprint`（Dart 直连） | sherpa SenseVoice + pyannote + 3dspeaker | `test/bench_local_models_test.dart` |

## 1. 识别文本正确性

| 语料 | 应得 | A 远程 Omi | B 本地 Flutter | C 本地 sherpa |
|---|---|---|---|---|
| t1_single | 带伞那句 | ✓ 全对 | ✓ 全对 | ✓ 全对 |
| t2_noise | （无语音→应空） | ✓ 空（正确拒绝） | ✓ 空（正确拒绝） | ✗ 误报 `。` |
| t3_dual_a | 晚饭那句 | ✓ | ✓ | ✓ |
| t3_dual_b | 起床那句 | ✓ `七点半` | ✓ `七点半` | ✓ `7点半`（数字未汉字化） |
| t3_dual_mix | 重叠 AB 两人 | 只出 B | 只出 B | 只出 B |

- **文本识别率**：三引擎对干净人声例句一致全对。
- **噪声门控**：A/B 有 VAD/静音门，`t2_noise` 干净返回空；C（sherpa 直连）无门，把 15s 噪声误报成 `。` → 原方案缺一道噪声门。
- **数字规范化（ITN）**：A/B 出「七点半」；C 出「7点半」。

## 2. 说话人分离 / 声纹

| 语料 | A 远程 Omi | B 本地 Flutter | C 本地 sherpa 分离 |
|---|---|---|---|
| t3_dual_mix（两人完全重叠） | 1 人（B） | 1 人 | pyannote 检出 2 段但归 1 人 |
| t3_dual_a / b（单人） | 1 人 ✓ | 1 人 ✓ | 1 人 ✓ |

- 完全重叠混音，三引擎均无法拆出两人（能量同窗叠加，无独立声源）。真实远场两人同时说话同理困难。
- C 的声纹区分（ERes2Net 512 维）：同文件自相似 ≈1.0；`dual_a` vs `dual_b`（不同人）0.54（明显分离）；`t1_single` vs `dual_a`（同音色）0.91（同人高相似）。端侧单段可分辨「谁在说」。

## 3. 延迟（同一 CPU，t1_single ≈5.7s 音频）

| 引擎 | 端到端 | RTF | 说明 |
|---|---|---|---|
| C 本地 sherpa 直连 | **0.7–0.85s** | ≈0.15 | 进程内模型，无 IO/HTTP |
| A 远程 Omi 后端 | 2–5.5s | ≈0.8 | 含 ssh 隧道 + 远端已 warm 的 FunASR |
| B 本地 Flutter + FunASR | 6–9s | 1.2–1.6 | 本地 FunASR-Nano CPU 推理最慢 |

- C 比 B 快一个数量级，比 A 快约 6×。
- B 瓶颈在 FunASR-Nano，不在 Flutter 后端（A 远端同源模型）。

## 4. 结论与建议

1. **识别文本能力三者相当**；本项目原方案（C sherpa）文本最深、延迟最低。
2. **C 两个缺口**：无噪声门（`t2_noise` 误报）、数字 ITN（`7点半`）。噪声门须用 Silero VAD（能量门挡不住棕色噪声，见 §6.1），并构建时注入 `SHERPA_VAD_MODEL`；中文 ITN 已开（`useInverseTextNormalization: true`）但模型层未汉字化数字，需后处理。
3. **重叠双人分离是共同瓶颈**，三引擎都无法解；部署应基于「近场交替说话」假设 + 多唤醒词/多设备声源分离，不指望单混音 STT 拆人。
4. **延迟取舍**：端侧实时字幕只有 sherpa 直连达标（<1s）；FunASR-Nano 与远端 Omi 适合长文本/离线归档。Flutter 后端要追平延迟，STT 上游应换 sherpa（已在 app 内），而非 FunASR-Nano。


## 5. 云端 ASR 对比（用户追问：能否追平/有优势）

云端口径：同 5 段 `ux-audit` 语料，同一台机器实测（2026-11-26）。

| 语料 | 硅基流动 SenseVoiceSmall | 硅基流动 XingChenASR-V3.2-Ultra | 云知声 U2-ASR (WSS) | 本地 sherpa SenseVoice (C) |
|---|---|---|---|---|
| t1_single | ✓ 全对 (1.19s) | ✓ 全对 (1.62s) | ✓ 全对 (1.95s) | ✓ 全对 (0.81s) |
| t2_noise | ✓ 空 (0.76s) | ✓ 空 (2.09s) | ✓ 空 (0.69s) | ✗ 误报 `。` (2.29s) |
| t3_dual_a | ✓ (1.41s) | ✓ (1.36s) | ✓ (1.37s) | ✓ (0.72s) |
| t3_dual_b | ✓ `7点半` (0.53s) | ✓ `七点半` (1.41s) | ✓ `7:30a.m.` (1.20s) | ✓ `7点半`→`7点半` (0.81s) |
| t3_dual_mix | 只出 B (0.49s) | 只出 B (1.35s) | 只出 B (1.14s) | 只出 B (0.66s) |

### 准确率结论（同 5 段语料，含 1 段纯噪声、1 段双人重叠）

- **干净人声 3 段**：云端三家与本地 sherpa 文本**逐字相同**，无一家更准。
- **噪声拒识**：云端三家 (硅基 ×2、云知声) 全部正确返回空；本地 sherpa **误报一个 `。`** — 唯一失分点，根因是无 VAD 前置门。
- **数字规范**：云知声 `7:30a.m.`（英文时间格式）、硅基 Ultra `七点半`、硅基 SenseVoice/本地 `7点半`。中文播报场景 `七点半` 最合适（硅基 Ultra 与云端 Omi 一致）。
- 因此：**本地 sherpa 在干净人声上与云端持平；唯一落后项是噪声拒识，可用 VAD 门追平（工程 1 天内可补）**。

### 延迟结论

| 引擎 | 5.7s 音频端到端 | 相对本地 sherpa |
|---|---|---|
| 本地 sherpa SenseVoice (C) | **0.66–0.85s** | 1× |
| 硅基流动 (L=北京) | 0.49–1.62s | ~1.5× |
| 云知声 WSS | 1.14–1.95s | ~2× |
| 本地 FunASR-Nano (B) | 6–9s | ~10× |
| 远程 Omi 后端 (A，含 ssh 隧道) | 2–5.5s | ~6× |

- 本地 sherpa 延迟最低，且**完全离线**（无网络抖动、无计费、无地区延迟）。
- 硅基流动在本机与美国/北京链路下 0.5–1.6s，接近本地；云知声 WSS 约 2×。

### 说话人分离/声纹（复用既有大批量报告，非本次 5 段）

同一批 10 段 TTS 混合对话（`build/unisound_diar_acceptance/report.md`、`build/owner_in_mix_acceptance/report.md`）：

| 方案 | 2 人 turnAcc | 3 人 turnAcc | 主人召回 | 非主人误判 | 主人轮准确率 |
|---|---|---|---|---|---|
| 云知声 U2-ASR + speaker_ids | 82.8% | 55.6% | 97.7% | 36.8% | 81.5% |
| 硅基流动 Diarize + 标签均值声纹 | **100.0%** | 66.7% | 100.0% | **7.9%** | **96.3%** |
| 本地逐段声纹 @0.55 | — | — | 97.7% | 2.6% | 97.5% |
| 本地逐段声纹 @0.85（生产默认） | — | — | 60.5% | 15.8% | 71.6% |

- **本地逐段声纹 @0.55 已超越云知声 U2-ASR（97.5% vs 81.5%）**，与硅基流动（96.3%）持平且误判率更低（2.6% vs 7.9%）。
- 生产默认 0.85 阈值过严（召回 60.5%），应下调到 0.55–0.65。
- 全部方案在 3 人场景都明显掉档（≤67%），这是共同瓶颈。

### 最终判断

1. **文本准确率**：本地 sherpa = 云端（干净人声完全一致）。差距只在噪声拒识，加 VAD 即追平。
2. **延迟**：本地 sherpa 快于所有云端（0.7s vs 0.5–2s 云、6–9s FunASR）。
3. **说话人/声纹**：本地逐段声纹 @0.55 略优于云知声、与硅基流动持平，且误判更低。
4. **可选项**：若需要长音频/方言鲁棒，可用硅基流动 XingChenASR-V3.2-Ultra 作云端备用（中文 ITN 更好）；但离线/隐私/成本场景，本地方案已经**追平并局部超出**。

产物：`build/local_bench_report.json`（本地模型原始指标）、`test/bench_local_models_test.dart`（可复跑基准）。

## 6. 长音频基准（空音 / 多噪空音 / 多人 / 重叠）

语料由 `tool/make_long_audio_bench.py` 从既有短句拼装，16k 单声道 WAV（`build/long_audio_bench/`）：

| 语料 | 时长 | 场景 | 应得 |
|---|---|---|---|
| `long_single` | 89.7s | 单人不间断长读 | ~251 字 |
| `long_silence` | 60.0s | 纯静音空音 | 0 字（应拒绝） |
| `long_noise` | 60.0s | 多噪空音（布朗+白噪+工频） | 0 字（应拒绝） |
| `long_multi` | 114.7s | 8 人交替混合 | 全转写 |
| `long_overlap` | 50.4s | 8 人 50% 重叠混音 | 尽量多转写 |

本地（sherpa SenseVoice int8，4 线程）— `flutter test test/bench_long_audio_test.dart`：

| 语料 | ASR 耗时 | RTF | 是否误报 | 说话人检出 |
|---|---|---|---|---|
| long_single | 18.5s | 0.206 | — | 7(gt1，过度) |
| long_silence | 9.0s | 0.150 | ✗**误报 `。`** | 0 |
| long_noise | 8.5s | 0.142 | ✗**误报 `。`** | 0 |
| long_multi | 21.5s | 0.188 | — | 7(gt8，缺1) |
| long_overlap | 6.3s | 0.126 | — | 7(gt8) |

云端与远程 Omi 同语料（`build/long_audio_bench/remote_*.json`、`cloud_report.json`）：

| 语料 | 远程Omi | 硅基SenseVoice | 硅基Ultra | 云知声U2 | 本地sherpa |
|---|---|---|---|---|---|
| long_silence | 0字✓(0.8s) | 0✓(1.1s) | 0✓(12.4s) | 0✓(1.3s) | **误报** |
| long_noise | 0字✓(0.7s) | 0✓(13.3s) | 0✓(11.8s) | 0✓(1.2s) | **误报** |
| long_single | 402字(56s) | 345字(2.1s) | 350字(13.6s) | 401字(10.6s) | 251字(18.5s) |
| long_multi | 511字(72s) | 504字(2.6s) | 459字(16.8s) | 508字(14.0s) | 375字(21.5s) |
| long_overlap | 292字(41s) | 32字(1.2s) | 250字(21.7s) | 333字(3.8s) | 13字(6.3s) |

### 长音频结论

1. **空音/多噪拒识仍是本地方案唯一明显短板**：60s 纯静音与多噪空音都误报成 `。`；云端三家 + 远程 Omi 全部正确返回空。根因同短音频——sherpa 直连无 VAD 前置门。**长音频下此缺陷比短音频更严重**（60s 全误报），VAD/能量门是必须项。
2. **转写完整度**：长单人与多人，远程 Omi / 云知声 / 硅基 Ultra 转写字数普遍高于本地 sherpa（×1.5–2），因为本地 SenseVoice 静音删除+边界更aggressive；重叠场景差异最大（远程 292 / 云知声 333 vs 本地 13 字）——本地重叠混音基本坍缩，云端能捞回较多。
3. **延迟**：本地 RTF 0.13–0.21 最稳（约 5×）、无网络；但绝对时长上云端对流式场景无差异（都需整段送完）。110s+ 长音频本地一次性推理 ~21s，仍在可接受的近实时边缘。
4. **说话人分离**：本地 pyannote 在长单人多段切分出 7 个说话人（gt=1，**过度分离**），多人 gt8 只剩 7——本地聚类对长音频的说话人稳定性弱于短句。这是本地 diar 的第二个待改进点（聚类阈值/质心合并），与云端 Diarize 对比见 §5 表。

产物：`build/long_audio_bench/{report.json,manifest.json,remote_*.json,cloud_report.json}`、`test/bench_long_audio_test.dart`、`tool/make_long_audio_bench.py`。

### 6.1 噪声门修复验证（实测，非推测）

对两套拒识门逐语料实测（`flutter test test/vad_gate_check_test.dart`）：

| 语料 | 应得 | 能量门 `pcmHasSpeech` @0.004 | Silero VAD `SherpaVadFilter` @0.5 |
|---|---|---|---|
| t2_noise（15s 布朗噪） | 无语音 | ✗ 判有语音 | ✓ 判无语音 |
| long_noise（60s 多噪） | 无语音 | ✗ 判有语音 | ✓ 判无语音 |
| long_silence（60s 静音） | 无语音 | ✓ | ✓ |
| t1_single / long_single / long_multi | 有语音 | ✓ | ✓ |

- **能量门不够**：布朗噪峰值约 10% 满幅，RMS 远高于 `absThresh=0.004`，能量门必过。能量门只能挡真静音。
- **Silero VAD 全对**：6/6 语料判定正确。模型在 `build/silero_vad.onnx`，但生产构建 `SHERPA_VAD_MODEL` 默认空 → 当前未启用。
- 结论修正：本地 sherpa 误报的修复不是「加能量门」，而是**构建时注入 Silero VAD 模型并常开 `SherpaVadFilter`**；`pcmHasSpeech` 只能作为廉价前置粗筛。

## 7. 开源测试场景与现成数据集（中文）

调研日期 2026-11-26。URL 均已访问；"免注册"= 无需账号即可下载部分或全部。ModelScope（魔搭社区）托管项已标注。

### 7.1 ASR 准确性 / 长音频

| 数据集 | 来源 | 领域 | 时长 | 说话人 | 标注 | 许可/获取 | 免注册 | 适用 |
|---|---|---|---|---|---|---|---|---|
| WenetSpeech | ModelScope `wenet/WenetSpeech`；OpenSLR SLR121 | 中文 YouTube+播客，10 类场景 | 22,435h（高置信标注 10,005h；L/M/S=10,005/1,000/100h） | 无说话人标注 | 转写+置信度；DEV 20h、TEST_NET 23h、TEST_MEETING 15h 远场 | 学术免费，压缩包需官网申请密码 | 否 | 长音频 ASR、真实噪声（TEST_MEETING 可当远场) |
| AISHELL-1 | OpenSLR SLR33；ModelScope `speech_asr/speech_asr_aishell1_trainsets` 等 | 中文朗读，安静室内 | 178h | 400 | 转写+说话人 ID+词典 | Apache-2.0，OpenSLR 直链 | 是 | 干净 ASR WER 基线（短句，非长音频） |
| aidatatang_200zh | OpenSLR SLR62（主站已 404，镜像 openslr.magicdatatech.com/62 仍在） | 中文朗读，安静 | 200h | 600 | 转写+说话人信息 | Kaldi recipe 免费；许可未核 | 是（镜像） | 干净基线 |
| MAGICDATA Mandarin Read | OpenSLR SLR68 | 中文朗读，手机录音，安静 | 755h | 1,080 | 转写（>98% 准确）+说话人元数据 | CC BY-NC-ND 4.0（非商用） | 是 | 干净基线 |
| ASR-CCmeetingSC | magichub.com | 中文在线会议，8kHz | 563h | 345 | 转写；说话人标注未说明 | **商业授权** | 否 | 会议长音频（仅商用） |

### 7.2 说话人分离 / 多人

| 数据集 | 来源 | 领域 | 时长 | 说话人 | 标注 | 许可/获取 | 免注册 | 适用 |
|---|---|---|---|---|---|---|---|---|
| AliMeeting (M2MeT) | ModelScope `modelscope/AliMeeting`；OpenSLR SLR119 | 真实会议，8 通道环形麦阵 + 每人耳麦近场，13 房间 | 118.75h（104.75/4/10 划分） | 每场 2–4 人，212+8+20 场，15–30 min/场 | 转写+说话人+逐句时间戳 | CC BY-SA 4.0，OSS 直链 | 是 | 分离 + 多人 ASR（**首选**） |
| AISHELL-4 | OpenSLR SLR111 | 真实会议，8 通道环形麦阵 | 120h | 每场 4–8 人，211 场 | 转写+说话人 VAD（分离 GT）；含重叠/噪声/快轮转 | CC BY-SA 4.0 | 是 | 会议分离（**与长音频压力场景最接近**） |
| AISHELL-5 | OpenSLR SLR159 | 车内，4 通道远场 + 近场 | >100h + 40h 噪声集 | 165 人，2–4 座，自由对话 | TextGrid 转写+分离 GT | CC BY-SA 4.0 | 是 | 车内噪声分离/识别 |
| MagicData-RAMC | OpenSLR SLR123；magichub.com | 中文双人电话对话，16kHz，351 段 | 180h（150/10/20） | 663（368男/295女） | 转写+VAD 时间戳+说话人性别/年龄/地域 | OpenSLR CC BY-NC-ND 4.0；MagicHub 免费账号 | 是（OpenSLR） | 双人分离 + 会话 ASR |

### 7.3 噪声鲁棒性

| 数据集 | 来源 | 领域 | 时长 | 标注 | 许可/获取 | 免注册 | 适用 |
|---|---|---|---|---|---|---|---|
| MUSAN | OpenSLR SLR17（MagicHub 镜像 `asr-musanaudio`） | 音乐/语音/噪声混合语料 | 11GB | 噪声类别 | CC BY 4.0 | 是 | **合成噪声混音原料（VAD 误报测试首选）** |
| HI-MIA (+SLR120 负例) | OpenSLR SLR85 | 中文/英文唤醒词，真实家居，16 通道环形阵 | 多通道 tar ~50GB | 关键词+说话人+目标/非目标 trial | Apache-2.0 | 是 | 远场家居噪声鲁棒性（兼声纹） |
| Common Voice zh-CN | Mozilla Data Collective 27.0；HF 镜像 `fsicoli/common_voice_17_0` | 众包网页/麦克风，环境多变 | 1,074.96h 录制 / 240.11h 校验 | 转写+自报年龄性别口音 | CC0（常述，未复核）；HF 镜像免注册 | 是（镜像） | 真实录音条件鲁棒性 |
| KeSpeech | ModelScope `evalscope/KeSpeech` | 标准普通话+8 种次方言，34 城 | 1,542h | 转写+说话人+地域/方言 | 学术免费（许可文本未核） | ModelScope 公开页 | **口音**鲁棒性 |
| ASR-CabNois | magichub.com | 车内噪声（胎噪/发动机/电台/人声） | 5.08h | 纯噪声 | CC BY-NC-ND 4.0；免费账号 | 否（登录墙） | 噪声混音原料 |
| ASR-MultiDeviCCSC | magichub.com | 中文对话，6 通道多设备同步 | 10h | 转写+每设备通道标签 | Magic Data 开源许可；免费账号 | 否 | 设备/通道鲁棒性 |

### 7.4 声纹 / 说话人确认

| 数据集 | 来源 | 领域 | 规模 | 说话人 | 标注 | 许可/获取 | 免注册 | 适用 |
|---|---|---|---|---|---|---|---|---|
| CN-Celeb v1+v2 | OpenSLR SLR82；cnceleb.org | 中文真实场景，11 类（影视/访谈/演唱/vlog…） | 1,200h+；60 万+ 句 | 3,000（v1 997 / v2 1,996） | 说话人+类别标签；无转写 | OpenSLR 页 CC BY-SA 4.0；官网限科研非商用 | 是（OpenSLR） | 中文声纹基准（含噪声/信道失配） |
| 3D-Speaker | 3dspeaker.github.io | 中文多设备（手机/笔电/麦克风阵），0.1–4m，14 方言 | 训练 ~190GB，测试 ~1.1GB | 10,000+ | 说话人+设备+距离+方言；跨设备/距离/方言 trial | CC BY-SA 4.0，OSS 直链 | 是 | 跨域声纹（**与耳蜗助听场景最接近**） |
| AISHELL-3 | OpenSLR SLR93 | 中文高保真朗读 | ~85h（88,035 句） | 218 | 转写+性别/年龄/口音 | Apache-2.0 | 是 | 干净条件声纹 sanity check |
| VoxCeleb1/2 | robots.ox.ac.uk（申请表单） | 多语种（含中文名人），以英文为主 | 未复核（论文：V1 ~15 万句 / V2 ~100 万句） | V1 1,251 / V2 6,114 | 说话人标签 | 科研申请；HF 镜像非官方 | 否 | 多语种压力集，非中文专用 |

### 7.5 结论与建议

1. **本仓自建语料已覆盖快速回归**：`ux-audit-20261116/audio-inject`（短句/噪声/双人重叠）+ `build/long_audio_bench`（长单人/空音/多噪/多人/重叠）够日常对比；无需外部数据集即可复跑 §1–§6。
2. **严格对比首选三个，均免注册、许可宽松**：
   - **AISHELL-4**（SLR111，120h，4–8 人真实会议、含重叠与噪声）— 直接对应「多人混合说话」。
   - **AliMeeting**（SLR119，118.75h，ModelScope 亦有）— 对应「会议多人 + 近场参考」。
   - **MUSAN**（SLR17，CC BY 4.0）— 噪声混音原料，补「多噪空音」覆盖到真实噪声类别。
3. **声纹**：3D-Speaker（跨设备/距离/方言）比 CN-Celeb 更贴近耳蜗真实使用；CN-Celeb 适合快速基准。
4. **长音频**：WenetSpeech TEST_MEETING（15h 远场会议）是唯一大体量中文长音频公开评测集，但需官网申请密码；无密码时用 AISHELL-4。
5. **魔搭社区直取**：`modelscope/AliMeeting`、`wenet/WenetSpeech`、`evalscope/KeSpeech`、`speech_asr/speech_asr_aishell1_*` 均可在 modelscope.cn 浏览；本仓已有 `tool/modelscope_asr_bench.py`（SenseVoice/paraformer 对比）与 `tool/modelscope_vad_bench.py`（FSMN-VAD vs 现有 VAD），可直接扩展接入上述数据集。
6. **未核实项（勿引用为事实）**：VoxCeleb 时长与条款、WenetSpeech 许可正文、aidatatang 许可、3D-Speaker 总时长、KeSpeech/Common Voice 许可正文、ModelScope 各数据集的匿名下载行为。
