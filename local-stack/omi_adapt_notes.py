import asyncio, os, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
import omi_reconcile
from utils.conversations.v3 import service
from database import conversations as conversations_db
uid = "local-dev-user"
cid = sys.argv[1] if len(sys.argv) > 1 else None
async def main():
    if cid:
        print(await service.reconcile(uid, on_open=True, conversation_id=cid))
    else:
        print(await service.reconcile(uid))
    await service.drain_processing(uid)
asyncio.run(main())
