#!/bin/sh
# Omi full-stack local harness (offline providers, port offset +100).
# Backend http://127.0.0.1:8100  Auth emulator 9199  Firestore 8185  LLM gateway 9180
# Local adaptations: gateway -> LiteLLM deepseek-flash; shaped notes + memory writes on.
# STT profiles: `stt` = faster-whisper (/v1 contract), `funasr` = Fun-ASR-Nano (same contract).
# Run one STT profile at a time: both bind 127.0.0.1:8200.
# TTS: `speaches` = Speaches OpenAI-compatible TTS on 127.0.0.1:8300 (Docker CPU image).
# NOTE: after dev-up, kill the stock gateway on :9180 and run: omi_harness.sh gateway
# 小蜗 local-stack: repo root is the parent of this script's directory.
STACK_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$STACK_DIR/.." && pwd)"
cd "$ROOT" || exit 1
export PROVIDER_MODE=offline OMI_HARNESS_PORT_OFFSET=100 OMI_DEV_HOST=127.0.0.1
export OMI_SHAPED_AGENT_MODE=on MEMORY_ENABLED=on OMI_LLM_GATEWAY_ALLOW_PROD_FEATURE_MODE=true
export OMI_STT_STUB=0 STT_PRERECORDED_MODEL=parakeet HOSTED_PARAKEET_API_URL=http://127.0.0.1:8200 PARAKEET_USE_V2=0
export OMI_STT_MODEL=small HF_ENDPOINT=https://hf-mirror.com
export PATH="$HOME/tools/bin:$PATH"
case "${1:-dev-up}" in
  stt) cd "$HOME/tools/omi-stt" && exec .venv/bin/python -m uvicorn server:app --host 127.0.0.1 --port 8200 ;;
  funasr-setup) cd "$STACK_DIR" && uv venv --python 3.11 .venv-funasr && uv pip install --python .venv-funasr/bin/python torch torchaudio --index-url https://download.pytorch.org/whl/cpu && uv pip install --python .venv-funasr/bin/python -r requirements-funasr.txt ;;
  funasr) cd "$STACK_DIR" && exec .venv-funasr/bin/python -m uvicorn omi_funasr_server:app --host 127.0.0.1 --port 8200 ;;
  speaches-setup) cd "$STACK_DIR" && docker build -t omi-speaches:local tool/speaches ;;
  speaches) exec docker run --rm --name omi-speaches -p 127.0.0.1:8300:8000 -v speaches-hf-cache:/home/ubuntu/.cache/huggingface/hub omi-speaches:local ;;
  speaches-model) curl -fsS -X POST http://127.0.0.1:8300/v1/models/speaches-ai/piper-zh_CN-huayan-medium && echo && curl -fsS http://127.0.0.1:8300/v1/audio/voices ;;
  gateway) exec "$ROOT/backend/.venv/bin/python" "$STACK_DIR/omi_gateway_local.py" ;;
  reconcile) exec "$ROOT/backend/.venv/bin/python" "$STACK_DIR/omi_reconcile.py" "${2:-local-dev-user}" ;;
  *) exec make "$@" ;;
esac
