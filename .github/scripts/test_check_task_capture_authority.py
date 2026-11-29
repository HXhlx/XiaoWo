#!/usr/bin/env python3
"""Behavioral cover for the INV-TASK-2 guard.

A guard that cannot fail is decoration, so each case here is the exact shape of
a defect that shipped on this path before the invariant existed.
"""

from __future__ import annotations

import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().parent / "check_task_capture_authority.py"
spec = importlib.util.spec_from_file_location("check_task_capture_authority", MODULE_PATH)
guard = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(guard)

CLEAN_SWIFT = (
    "protocol CanonicalScreenCandidateClient: Sendable {\n"
    "  func create(_ c: X, idempotencyKey: String) async throws -> Y\n"
    "}\n"
    "struct ScreenCandidateAdapter { func policy() -> Policy { return .pendingCandidate } }\n"
)


class FrozenFixtureTests(unittest.TestCase):
    def _guard(self, cases, swift: str = CLEAN_SWIFT) -> list[str]:
        with tempfile.TemporaryDirectory() as temp_dir:
            fixture = Path(temp_dir) / "capture_v2.json"
            adapter = Path(temp_dir) / "ScreenCandidateAdapter.swift"
            fixture.write_text(json.dumps({"schema_version": 1, "cases": cases}), encoding="utf-8")
            adapter.write_text(swift, encoding="utf-8")
            return guard.check(fixture, adapter)

    def test_rejects_the_two_outcomes_that_created_tasks(self):
        for outcome in ("auto_accept_silent", "create_direct"):
            with self.subTest(outcome=outcome):
                failures = self._guard([{"id": "case", "expected": {"outcome": outcome}}])
                self.assertTrue(any(outcome in failure for failure in failures), failures)

    def test_allows_the_surviving_outcomes(self):
        cases = [{"id": outcome, "expected": {"outcome": outcome}} for outcome in (
            "pending_candidate", "ignore", "propose_enrichment", "propose_update", "propose_completion",
        )]
        self.assertEqual(self._guard(cases), [])

    def test_reports_a_malformed_fixture(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            fixture = Path(temp_dir) / "capture_v2.json"
            adapter = Path(temp_dir) / "ScreenCandidateAdapter.swift"
            fixture.write_text("{not json", encoding="utf-8")
            adapter.write_text(CLEAN_SWIFT, encoding="utf-8")
            failures = guard.check(fixture, adapter)
        self.assertTrue(any("not valid JSON" in failure for failure in failures), failures)


class ScreenPolicyTests(unittest.TestCase):
    def test_rejects_the_swift_twins(self):
        for outcome in ("autoAcceptSilent", "createDirect"):
            with self.subTest(outcome=outcome):
                self.assertTrue(guard.FORBIDDEN_SWIFT_OUTCOME.search(f"    return .{outcome}"))
        self.assertIsNone(guard.FORBIDDEN_SWIFT_OUTCOME.search("    return .pendingCandidate"))

    def test_finds_an_accept_on_the_capture_client(self):
        swift = (
            "protocol CanonicalScreenCandidateClient: Sendable {\n"
            "  func create(_ c: X, idempotencyKey: String) async throws -> Y\n"
            "  func accept(candidateID: String) async throws -> Y\n"
            "}\n"
        )
        self.assertTrue(guard.SWIFT_ACCEPT_DECL.search(guard._client_protocol_body(swift)))

    def test_create_only_protocol_passes(self):
        swift = (
            "protocol CanonicalScreenCandidateClient: Sendable {\n"
            "  func create(_ c: X, idempotencyKey: String) async throws -> Y\n"
            "}\n"
            "struct Elsewhere { func accept(candidateID: String) {} }\n"
        )
        self.assertIsNone(guard.SWIFT_ACCEPT_DECL.search(guard._client_protocol_body(swift)))


class RepositoryStateTests(unittest.TestCase):
    def test_the_guard_passes_on_this_checkout(self):
        self.assertEqual(guard.main(), 0)


if __name__ == "__main__":
    unittest.main()
