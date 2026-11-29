# INV-MEM-4: Canonical promotion is the sole Long-term authority

**Status:** proposed
**Proposed on:** 2026-07-27
**Statement:** All new canonical intake starts in Short-term, one consolidation
decision gives every pending item exactly one terminal route, and only an
atomically receipted, graph-backed promotion may admit an item to Long-term.
Default access collapses canonical lineage, while keyword, vector,
compatibility, and shared-graph projections remain retryable derived views.

This rule and its guards must remain unchanged for seven days before a separate
PR may promote it to `locked`.

## MUST NOT

- Admit newly captured conversation, explicit-user, import, API, plugin, or
  integration input directly to Long-term or Archive. Historical
  migration/backfill is not new intake and remains governed by its explicit
  migration policy.
- Leave a pending Short-term item without exactly one consolidation route, or
  apply more than one of `promote`, `archive`, `review`, and `reject` to it.
- Treat the Short-term TTL alone as a terminal route or hide an expired active
  item before canonical apply records its disposition.
- Add a generic, batch/daily, call-site, or user-asserted fast-track promotion
  pass alongside the consolidation route.
- Commit a new active Short-term → Long-term transition without validating a
  server-authored promotion admission receipt and atomically writing the
  version-fenced per-memory graph assertion with the item, ledger head/commit,
  operation result, and outbox events.
- Return both a Short-term alias and its Long-term canonical survivor in a
  default list or search result.
- Treat keyword, vector, compatibility, or shared-graph projections as
  authoritative state.
- Send restricted memory content to a search, embedding, or vector provider.
- Acknowledge an outbox-backed projection event before its idempotent write
  succeeds and its post-write authoritative fence is reconciled.

## Surfaces

- Canonical capture, maintenance, consolidation, and apply transactions
- Chat / agent / MCP memory retrieval
- Keyword, vector, compatibility, and graph projections

## Guard tests

- No guard runs in this fork: every guard below lived in the removed backend's unit suite.
 The statement still binds client decoders and surfaces; re-lock with a client-side guard if one lands.
> Coverage gap: `test_ws_i_write_convergence.py` (1,398 lines) was deleted by
> `5724a10084` "converge universal memory and task authority" and this list was
> never updated. It is removed here so the remaining guards can be verified
> continuously; whether its coverage was absorbed elsewhere is unconfirmed and
> belongs to the memory owner.

## Path globs


## PR rule

Name `INV-MEM-4` in the PR body while this proposal is in scope. Proposed
invariants are design notes and are not CI-enforced until separately locked.
