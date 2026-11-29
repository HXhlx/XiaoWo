# INV-MEM-1: Exactly three product memory tiers

**Status:** proposed
**Statement:** Product memory has exactly three tiers — `short_term`,
`long_term`, and `archive` — with one canonical product-memory collection and a
default access policy of Short-term + Long-term.

## MUST NOT

- Invent additional user-visible product tiers (e.g. “context-only” as a tier).
- Create separate canonical Short-term and Archive collections.
- Make Archive part of default chat/agent/MCP/third-party memory access without
  an explicit Archive operation and applicable policy.

Under the authorized 2026-10-23 incident mitigation, while
`MEMORY_UNDECIDED_VISIBLE` is on, unresolved Review remains Short-term.
The mitigation may also project historical rows parked in Archive
with `promotion.route=review` as Short-term under `MEMORY_UNDECIDED_VISIBLE`.
It preserves the stored audit trail and all status, source, sensitivity, owner
rejection and product-grant fences. No other Archive outcome gains default
access. The guard recognizes only that exact gated reclassification and checks
that widening its route condition remains an offender.

## Owner-summary background exception

Owner ruling 2026-11-15 authorizes the episode summary agent to search all
memory tiers inside its own user's account, including Archive. This is an
explicit owner-summary operation, not a widening of default chat/MCP or
third-party access. Categories and attribution are provenance information,
not in-account exclusion rules for this operation. Deleted, user-rejected,
invalidated and chat-locked memories remain excluded; account ownership,
authoritative hydration and suppression checks remain mandatory. No memory
write, promotion or product tier changes.

## Surfaces

- Backend memory APIs and storage
- Chat / agent / MCP memory retrieval
- Mobile and desktop memory UI (tier labels, filter, provenance, delete)

## Guard tests

- No guard runs in this fork: enforcement lived in the removed backend's unit suite, and the normative
  architecture and domain model docs left with that tree.
 The statement still binds client decoders and surfaces; re-lock with a client-side guard if one lands.
## Path globs

- `app/lib/pages/memories/**`
- `app/lib/backend/schema/memory.dart`
- `desktop/macos/Desktop/Sources/MainWindow/Pages/MemoryGraph/**`
- `desktop/macos/Desktop/Sources/MemoryExportService.swift`
- `desktop/macos/Desktop/Sources/MemoryBankConnector.swift`
- `desktop/macos/Desktop/Sources/Rewind/Core/MemoryStorage.swift`
- `desktop/macos/Desktop/Sources/Rewind/Core/MemoryModels.swift`

## PR rule

Name `INV-MEM-1` in the PR body if you touch the path globs above.
