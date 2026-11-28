"""llm-gateway with OPENAI_* pointed at the local LiteLLM proxy.
The offline harness strips provider keys from child env, so the stock gateway
cannot reach any LLM; this wrapper re-adds a local-only credential after the
allowlist filter. Usage: omi_harness.sh gateway (listens on :9180).

小蜗 local-stack: repo root is the parent of this file's directory.
The LiteLLM key is read from the repo-root .env (gitignored), falling back to
the legacy cochlearimplant_flutter .env so the old key entry keeps working.
"""
import os, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "backend"))
sys.path.insert(0, str(ROOT / "scripts/dev-harness"))
from dev_harness import config
cfg = config.load_config(ROOT, env={**os.environ, "PROVIDER_MODE": "offline", "OMI_HARNESS_PORT_OFFSET": "100", "OMI_DEV_HOST": "127.0.0.1"})
env = config.child_env_for(cfg)
litellm_key = ""
env_files = [ROOT / ".env", Path(os.path.expanduser("~/project/audio/cochlearimplant_flutter/.env"))]
for env_file in env_files:
    if not env_file.exists():
        continue
    for line in env_file.read_text().splitlines():
        if line.startswith("LITELLM_API_KEY="):
            litellm_key = line.split("=", 1)[1].strip()
    if litellm_key:
        break
env["OPENAI_BASE_URL"] = "http://127.0.0.1:4000/v1"
env["OPENAI_API_KEY"] = litellm_key
os.chdir(ROOT / "backend")
os.execve(sys.executable, [sys.executable, "-m", "uvicorn", "llm_gateway.main:app", "--host", "0.0.0.0", "--port", "9180"], env)
