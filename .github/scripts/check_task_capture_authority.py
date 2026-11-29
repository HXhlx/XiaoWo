#!/usr/bin/env python3
"""INV-TASK-2 guard: capture that proposes may never accept or create.

Three structural facts, each the shape of a defect that actually shipped:

1. No capture-policy outcome may mean "create a task now". ``auto_accept_silent``
   and ``create_direct`` are deleted, not disabled. The policy surface this fork
   still owns is the frozen capture fixture
   (``contracts/task_intelligence_capture_v2.json``): every expected outcome in
   it must stay disjoint from the creating ones.
2. The desktop screen-capture policy may not return a creating outcome.
3. The desktop screen-capture client may not expose an ``accept`` at all — a
   delivery path that can accept will eventually be wired to.

Which conversations propose and which write is behaviour, not text, and lives
with the remote service; the desktop fixture test
(TaskIntelligenceContractFixtureTests.swift) covers the client half.

Stdlib-only, no network. Wired from .github/checks-manifest.yaml.
"""

from __future__ import annotations

import json
import sys
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]

CAPTURE_FIXTURE = ROOT / "contracts/task_intelligence_capture_v2.json"
SCREEN_ADAPTER = ROOT / "desktop/macos/Desktop/Sources/ProactiveAssistants/Assistants/TaskExtraction/ScreenCandidateAdapter.swift"

# Matches the construction, not the word: the files legitimately name these
# outcomes in comments explaining why they no longer exist.
FORBIDDEN_SWIFT_OUTCOME = re.compile(r"return\s+\.(autoAcceptSilent|createDirect)\b")
SWIFT_ACCEPT_DECL = re.compile(r"^\s*func\s+accept\s*\(", re.MULTILINE)
CREATING_OUTCOMES = frozenset({"auto_accept_silent", "create_direct"})


def _read(path: Path, failures: list[str]) -> str:
    if not path.is_file():
        failures.append(f"missing required source: {path.relative_to(ROOT) if path.is_relative_to(ROOT) else path}")
        return ""
    return path.read_text(encoding="utf-8")


def _client_protocol_body(text: str) -> str:
    """Return the CanonicalScreenCandidateClient protocol body, or '' when absent."""
    match = re.search(r"protocol\s+CanonicalScreenCandidateClient[^{]*\{", text)
    if not match:
        return ""
    depth, i = 1, match.end()
    while i < len(text) and depth:
        depth += (text[i] == "{") - (text[i] == "}")
        i += 1
    return text[match.end() : i - 1]


def check(fixture: Path = CAPTURE_FIXTURE, screen_adapter: Path = SCREEN_ADAPTER) -> list[str]:
    failures: list[str] = []

    fixture_text = _read(fixture, failures)
    if fixture_text:
        try:
            cases = json.loads(fixture_text).get("cases", [])
        except json.JSONDecodeError as exc:
            failures.append(f"{fixture.name} is not valid JSON: {exc}")
            cases = []
        for case in cases:
            outcome = (case.get("expected") or {}).get("outcome")
            if outcome in CREATING_OUTCOMES:
                failures.append(
                    f"frozen capture case '{case.get('id')}' expects '{outcome}'. INV-TASK-2: no capture "
                    f"outcome may create a task; expected outcomes are pending_candidate, ignore or a proposal."
                )

    swift = _read(screen_adapter, failures)
    for hit in FORBIDDEN_SWIFT_OUTCOME.finditer(swift):
        failures.append(
            f"ScreenCandidateAdapter returns .{hit.group(1)}. INV-TASK-2: the screen policy must "
            f"stay in parity with the backend and may not create a task."
        )
    if SWIFT_ACCEPT_DECL.search(_client_protocol_body(swift)):
        failures.append(
            "CanonicalScreenCandidateClient declares accept(). INV-TASK-2: the capture pipeline "
            "must have no acceptance path."
        )

    return failures


def main() -> int:
    failures = check()
    if failures:
        print("FAIL: INV-TASK-2 task-capture authority")
        for failure in failures:
            print(f"- {failure}")
        return 1

    print("check_task_capture_authority: INV-TASK-2 holds (proposing capture never accepts or creates)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
