# INV-MEM-5: Universal memory and task authority

**Status:** proposed

**Proposed on:** 2026-08-11

**Statement:** Every authenticated account uses one canonical memory policy and one task-intelligence policy. Historical memory and staged-task documents may remain physically readable through bounded compatibility adapters, but UID allowlists, store origin, clients, and rollout metadata never select a different product authority.

This rule and its guards must remain unchanged for seven days before a separate PR may promote it to `locked`.

## MUST NOT

- Grant or deny memory, task intelligence, goals, workstreams, recommendations, or Chat-first through a fixed UID list.
- Route an account to different memory or task business logic because it is enrolled, dogfood, canonical, legacy, or outside a cohort.
- Create or mutate a historical `users/{uid}/memories` row after universal canonical writes are enabled, except idempotent redaction/deletion owned by lazy materialization or account deletion.
- Treat the historical adapter as a mutation, lifecycle, privacy, graph, vector, or task authority.
- Fall back to a legacy writer or unfenced historical read when canonical state, tombstone, generation, or readiness validation fails.
- Expose the same logical record twice because canonical and historical physical records coexist.
- Use text similarity to infer record identity, mutation ownership, or deletion precedence.
- Require a bulk historical backfill, LLM reprocessing, or re-embedding before an existing user can use universal memory or task features.
- Remove account-generation, ownership, idempotency, device, privacy, proactive-user-choice, or global incident/cost fences while deleting cohort logic.
- Let export, delete-all, account deletion, source deletion, search, graph, MCP, developer tools, or released client APIs bypass the universal authority.

## Surfaces

- Memory REST, chat, agent, MCP, tools, integration, developer, import, and conversation-processing paths
- Memory apply, consolidation, maintenance, graph, search/vector/keyword projection, review, privacy, export, and account deletion
- Task Candidate, action-item, goal, workstream, recurrence, recommendation, Chat-first, staged-task compatibility, and proactive interruption paths
- Flutter, macOS, Windows, web, OpenAPI, generated clients, runtime/deploy contracts, runbooks, and operational telemetry

## Guard tests

- No guard runs in this fork: the authority tests and the OpenAPI compatibility check lived in the removed backend.
 The statement still binds client decoders and surfaces; re-lock with a client-side guard if one lands.
Guard names may be refined during implementation, but equivalent behavioral and static coverage must land in the same PR before this proposal can be locked.

## Path globs

Also binding, though not expressible as a glob: the deleted UID-cohort selectors, and any attempted replacement of them.

- `app/lib/backend/http/api/memories.dart`
- `app/lib/backend/schema/memory.dart`
- `desktop/macos/Desktop/Sources/**`
- `desktop/windows/src/**`

## PR rule

Do **not** require naming. This invariant's globs cover both desktop application
trees, so a citation here would fire on every desktop PR and become a token people
paste unread. The guards listed above carry the floor instead — the INV-UI-1 pattern.

## Related invariants

- `INV-MEM-1`: exactly three product memory layers and default access policy
- `INV-MEM-2`: vector results hydrate against authoritative state
- `INV-MEM-3`: canonical failure never bleeds into legacy fallback
- `INV-MEM-4`: canonical consolidation is the sole new Long-term admission authority
- `INV-TASK-1`: task list completeness and bounded pagination
- `INV-CUTOVER-1`: account-generation and whole-account cutover authority must not be duplicated
- `INV-DATA-1`: production-family identity and data-plane continuity
- `INV-INT-1`: integration behavior is contract- and harness-backed

## Implementation record

The convergence epic (`backend/docs/epics/universal_memory_task_convergence.md`) left with the backend tree; this doc is now the scope record.
