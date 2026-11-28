# local-stack — 小蜗本地栈

本目录是小蜗(XiaoWo)的本地离线运行栈,从 cochlearimplant_flutter 项目迁移而来(原位于该项目根目录的 `omi_*.py` / `omi_harness.sh` 等文件)。迁移后路径全部按本仓库根推导,不再依赖 `third_party/omi` 子模块。

本仓库基于开源项目 [omi](https://github.com/BasedHardware/omi) 二次开发。本目录名称保留 `omi_` 前缀,与上游 harness 的环境变量(`OMI_*`)与脚本名保持一致,方便对齐上游文档。

## 组成

| 文件 | 作用 |
|---|---|
| `omi_harness.sh` | 全栈本地 harness 入口(离线 provider,端口偏移 +100):后端 8100、Auth 模拟器 9199、Firestore 8185、LLM 网关 9180 |
| `omi_funasr_server.py` | Fun-ASR-Nano STT 端点(:8200),Parakeet 兼容契约(/v1 /v2 /v3/stream) |
| `omi_stt_server.py` | faster-whisper STT 端点(:8200),同一契约 |
| `omi_gateway_local.py` | llm-gateway 包装,OPENAI_* 指向本地 LiteLLM 代理(:9180) |
| `omi_reconcile.py` | Cloud Tasks sweeper 的本地替身:重算 v3 待定会话 |
| `omi_adapt_notes.py` | 手动开发辅助:触发会话 reconcile/notes 重算 |
| `omi_frigate_bridge.py` | Frigate → Omi 事件桥接契约(占位;Frigate 子模块在 cochlearimplant_flutter) |
| `requirements-funasr.txt` | Fun-ASR venv 依赖清单 |
| `tool/speaches/Dockerfile` | Speaches 中文 TTS 镜像(CJK 去除 bug 修复) |
| `tool/*.py` | Fun-ASR 基准门、Speaches 冒烟测试、FunASR 契约测试 |
| `patches/*.patch` | 当年对上游 omi 的本地改动补丁存档(现已并入本仓库分支,仅作历史参考) |
| `docs/*.md` | STT 引擎横向对比、omi Android 本地分支部署状态 |

## 用法

```sh
sh local-stack/omi_harness.sh dev-up        # 起全栈
sh local-stack/omi_harness.sh funasr-setup  # 建 .venv-funasr
sh local-stack/omi_harness.sh funasr        # 起 FunASR STT(:8200)
sh local-stack/omi_harness.sh stt          # 或 faster-whisper STT(:8200)
sh local-stack/omi_harness.sh gateway      # dev-up 后替换 :9180 网关
sh local-stack/omi_harness.sh reconcile [uid]
```

## 密钥

`omi_gateway_local.py` 从仓库根 `.env`(已 gitignore)读取 `LITELLM_API_KEY=...`;不存在时回退读取 `~/project/audio/cochlearimplant_flutter/.env` 的同名条目。建 `.env` 示例:

```
LITELLM_API_KEY=sk-litellm-xxxx
LLM_MODEL=deepseek-flash
```

## 上游

- 上游仓库:https://github.com/BasedHardware/omi(MIT)
- fork 起点:https://github.com/HXhlx/omi(分支 `windows-zh-adapt` 为本地中文适配主线)
