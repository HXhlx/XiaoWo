"""Local stand-in for the Cloud Tasks sweeper: reconcile v3-pending conversations.

小蜗 local-stack: repo root is the parent of this file's directory.
"""
import asyncio, os, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "backend"))
os.environ.setdefault("FIRESTORE_EMULATOR_HOST", "127.0.0.1:8185")
os.environ.setdefault("FIREBASE_AUTH_EMULATOR_HOST", "127.0.0.1:9199")
os.environ.setdefault("FIREBASE_PROJECT_ID", "demo-omi-local")
os.environ.setdefault("FIRESTORE_DATABASE_ID", "(default)")
os.environ.setdefault("REDIS_DB_HOST", "127.0.0.1")
os.environ.setdefault("REDIS_DB_PORT", "6480")
os.environ.setdefault("ENCRYPTION_SECRET", "omi_local_dev_harness_32_byte_test_secret_not_prod")
os.environ.setdefault("ENVIRONMENT", "local-dev-harness")
os.environ.setdefault("OMI_ENV_STAGE", "offline")
os.environ.setdefault("OMI_STT_STUB", "0")
os.environ.setdefault("STT_PRERECORDED_MODEL", "parakeet")
os.environ.setdefault("HOSTED_PARAKEET_API_URL", "http://127.0.0.1:8200")
os.environ.setdefault("PARAKEET_USE_V2", "0")
os.environ.setdefault("OMI_SHAPED_AGENT_MODE", "on")
os.environ.setdefault("MEMORY_ENABLED", "on")
os.environ.setdefault("OMI_LLM_GATEWAY_ALLOW_PROD_FEATURE_MODE", "true")
os.environ.setdefault("OMI_LLM_GATEWAY_URL", "http://127.0.0.1:9180")
os.environ.setdefault("OMI_LLM_GATEWAY_SERVICE_TOKEN", "local-dev-llm-gateway-service-token-not-real:default")
os.environ.setdefault("OMI_LLM_GATEWAY_FEATURE_MODE", "gateway")
os.environ.setdefault("BASE_API_URL", "http://127.0.0.1:8100")
os.environ.setdefault("API_BASE_URL", "http://127.0.0.1:8100")
os.environ.setdefault("TYPESENSE_HOST", "127.0.0.1")
os.environ.setdefault("TYPESENSE_HOST_PORT", "8208")
os.environ.setdefault("TYPESENSE_API_KEY", "local-typesense-api-key-not-real")
os.environ.setdefault("TYPESENSE_PROTOCOL", "http")
os.environ.setdefault("OMI_LOCAL_STORAGE_ROOT", str(ROOT / ".local/dev-harness/default/services/storage"))
os.environ.setdefault("OMI_LOCAL_STORAGE_BASE_URL", "http://127.0.0.1:8100/_local/storage")
from utils.conversations.v3 import service, triggers
# local: no Cloud Tasks emulator; dispatch is a no-op, omi_harness.sh reconcile drains.
def _noop_enqueue(*a, **k):
    return None
triggers.enqueue = _noop_enqueue
import utils.conversations.v3.service as _svc
import utils.conversations.v3.created as _created
import utils.conversations.v3.processing as _proc
import utils.conversations.v3.summary as _summ
for _m in (_svc, _created, _proc, _summ):
    if hasattr(_m, "enqueue"):
        _m.enqueue = _noop_enqueue
async def main():
    uid = sys.argv[1] if len(sys.argv) > 1 else "local-dev-user"
    print(await service.reconcile(uid))
    await service.drain_processing(uid)
asyncio.run(main())
