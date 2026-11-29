# INV-MEM-3: Universal memory authority fails closed

**Status:** proposed
**Statement:** Every authenticated account uses the universal memory authority.
Canonical state, historical suppression, generation, authorization, and global
readiness failures must fail closed. The historical adapter is a read-only input
to that authority, never a recovery route around a failed canonical check.

## MUST NOT

- Return a historical row when its canonical item, override, tombstone,
  generation fence, product grant, or global readiness state cannot be checked.
- Bypass `MemoryService` through a direct legacy reader when canonical or
  provider hydration is unavailable.
- Turn a global intake pause into permission to write historical memory.
- Let a global intake pause block privacy tombstones or account deletion.

## Surfaces

- `utils.memory.memory_service` universal reads, mutations, and historical suppression
- `utils.memory.default_read_rollout` global readiness and product grants
- `utils.memory.product_memory_read_service` and search/tool hydration
- memory REST, chat, MCP, developer, integration, export, and deletion surfaces

## Guard tests

- No guard runs in this fork: the fail-closed tests lived in the removed backend's unit suite.
 The statement still binds client decoders and surfaces; re-lock with a client-side guard if one lands.
## Path globs


## PR rule

Name `INV-MEM-3` in the PR body if you touch the path globs above.

## Related

- [memory-tiers.md](./memory-tiers.md) — INV-MEM-1 tier vocabulary
- [memory-vector-hydration.md](./memory-vector-hydration.md) — INV-MEM-2 vector
  hydration fail-closed
- [universal-memory-task-authority.md](./universal-memory-task-authority.md) —
  INV-MEM-5 universal product authority
