# INV-TASK-2: Capture proposes only where a Suggested surface exists

**Status:** locked

**Statement:** Screen capture, proactive capture, and desktop conversation capture never write a task. Each derived task is a pending Candidate that becomes an action item only through an explicit user gesture, and a Candidate nobody acts on expires rather than accumulating. A client with no Suggested surface is not proposed to at all: its conversation extraction writes what the conservative prompt admits, and admits nothing when nothing qualifies.

## Why

Measured on a dogfood account on 2026-08-20: of 124 surviving action items, 3 carried `source='manual'`. 340 of 353 accepted Candidates were accepted within two seconds of creation — machine acceptance, not a human gesture — and 1,014 Candidates sat pending with no expiry, growing by ~100/day. Four independent code paths were writing automatic tasks directly, each of them a fallback rather than a happy path.

That volume is a property of screen capture, which samples continuously. Conversation extraction is bounded by the conversation and gated by a prompt that admits explicit "Hey Omi" commands and the few concrete commitments, or returns nothing. Proposing from it on a client with nowhere to review proposals is the failure this invariant exists to prevent, one level up: between 2026-08-23 and 2026-08-30 every phone, pendant and watch conversation produced Candidates no mobile surface renders, and they expired unseen at two days. Where review is possible the queue holds; where it is not, the extractor's own filter decides and the result is a task.

## MUST NOT

- Return a capture-policy outcome that means "create a task now". `auto_accept_silent` and `create_direct` are deleted, not disabled.
- Create a Candidate and accept it in the same request, on any surface.
- Fall back to an action-item writer when the Candidate path is unavailable, disabled, or errors on a proposing surface. Defer and retry instead; silence is the correct failure.
- Let a rollout, workflow mode, or capability default route capture onto a writer. `off` is what a control endpoint reports when its own read fails, so it must be inert, never "legacy staging".
- Expose an acceptance path on a capture-delivery client. A pipeline that *can* accept eventually will.
- Let one rejected extraction item drag its siblings onto a writer. Policy rejection is per item.
- Propose to a client whose Suggested surface does not exist. A Candidate nothing renders is a dropped task that also costs storage.
- Give a writing surface the loose extraction prompt. Without a review queue, the prompt is the filter.
- Let the remote service and desktop capture policies diverge. They share one frozen fixture.

## Surfaces

- Desktop conversation extraction, the shared capture policy, and the Candidate lifecycle
- Desktop screen extraction, candidate delivery, and the suggestion moment
- Suggested-task projections on desktop, and the conversation-summary action-item list
- Conversation extraction on clients with no Suggested surface — in scope for the writing half: the source predicate and the conservative prompt
- Chat, MCP, developer API and manual create — **out of scope**: these carry a real user gesture and write directly by design

## Guard tests

- `.github/scripts/check_task_capture_authority.py` — static: the frozen capture fixture expects no creating outcome, the desktop screen policy returns no creating outcome, and the capture client declares no accept
- `.github/scripts/test_check_task_capture_authority.py` — proves that guard fails on each shape that shipped
- `desktop/macos/Desktop/Tests/TaskIntelligenceContractFixtureTests.swift` — no workflow mode permits a legacy effect; delivery leaves the proposal pending
- `desktop/macos/Desktop/Tests/ConversationSummaryTaskPromoterTests.swift` — explicit summary gesture uses separate prepare/accept calls, fences owner changes, and persists its receipt instead of falling back to manual creation

## Path globs

- `contracts/task_intelligence_capture_v2.json`
- `desktop/macos/Desktop/Sources/ProactiveAssistants/Assistants/TaskExtraction/**`
- `desktop/macos/Desktop/Sources/MainWindow/Tasks/SuggestedTasksStore.swift`
- `desktop/macos/Desktop/Sources/MainWindow/Conversations/ConversationSummaryTaskPromoter.swift`
- `desktop/macos/Desktop/Sources/MainWindow/Pages/ConversationDetailSections.swift`

## PR rule

Name this invariant ID in the PR body if you touch the path globs above.
