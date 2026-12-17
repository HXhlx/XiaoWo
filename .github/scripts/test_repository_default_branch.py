#!/usr/bin/env python3
"""Offline tests for the default-branch resolver the mobile store lane uses."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import repository_default_branch as resolver  # noqa: E402

REPOSITORY = "HXhlx/XiaoWo"


def write_payload(payload: object) -> str:
    """Write an event payload to a temporary file and return its path."""
    directory = tempfile.mkdtemp()
    path = os.path.join(directory, "event.json")
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(payload, handle)
    return path


class EventPayloadTests(unittest.TestCase):
    def test_the_event_payload_is_the_primary_source(self):
        path = write_payload({"repository": {"default_branch": "xiaowo-main"}})
        self.assertEqual(resolver.branch_from_event_payload(path), "xiaowo-main")

    def test_an_event_without_a_repository_object_yields_nothing(self):
        for payload in ({}, {"repository": {}}, {"repository": {"default_branch": ""}}, {"repository": 7}, []):
            with self.subTest(payload=payload):
                path = write_payload(payload)
                self.assertIsNone(resolver.branch_from_event_payload(path))

    def test_an_unreadable_payload_yields_nothing(self):
        self.assertIsNone(resolver.branch_from_event_payload("/nonexistent/event.json"))
        self.assertIsNone(resolver.branch_from_event_payload(""))


class ResolutionTests(unittest.TestCase):
    def test_the_event_payload_wins_over_the_api(self):
        path = write_payload({"repository": {"default_branch": "xiaowo-main"}})
        with patch.object(resolver, "branch_from_api", return_value="main") as api:
            branch = resolver.resolve_default_branch(REPOSITORY, event_payload_path=path)
        self.assertEqual(branch, "xiaowo-main")
        api.assert_not_called()

    def test_the_api_is_the_fallback(self):
        with patch.object(resolver, "branch_from_api", return_value="main") as api:
            branch = resolver.resolve_default_branch(REPOSITORY, event_payload_path="")
        self.assertEqual(branch, "main")
        api.assert_called_once_with(REPOSITORY)

    def test_an_unresolvable_branch_fails_closed_instead_of_guessing(self):
        with patch.object(resolver, "branch_from_api", return_value=None):
            with self.assertRaises(resolver.DefaultBranchError):
                resolver.resolve_default_branch(REPOSITORY, event_payload_path="")

    def test_a_malformed_candidate_is_not_accepted(self):
        # A branch name may not start with a dash (git reads it as an option),
        # may not contain whitespace, and may not be empty. The accepted shape
        # is the one the release gate already uses for the same value.
        for candidate in ("-main", "with space", "", "  ", "main branch"):
            with self.subTest(candidate=candidate):
                with self.assertRaises(resolver.DefaultBranchError):
                    resolver.validate_branch(candidate)
        self.assertEqual(resolver.validate_branch("release/1.2"), "release/1.2")


class ApiLookupTests(unittest.TestCase):
    def test_the_api_reads_the_repository_default_branch(self):
        completed = subprocess.CompletedProcess([], 0, stdout="xiaowo-main\n")
        with patch.object(resolver.subprocess, "run", return_value=completed) as run:
            self.assertEqual(resolver.branch_from_api(REPOSITORY), "xiaowo-main")
        self.assertIn(f"repos/{REPOSITORY}", run.call_args.args[0])

    def test_an_unreachable_api_yields_nothing(self):
        with patch.object(resolver.subprocess, "run", side_effect=OSError("no gh")):
            self.assertIsNone(resolver.branch_from_api(REPOSITORY))
        with patch.object(resolver.subprocess, "run", side_effect=subprocess.CalledProcessError(1, ["gh"])):
            self.assertIsNone(resolver.branch_from_api(REPOSITORY))
        self.assertIsNone(resolver.branch_from_api(""))


class CommandLineTests(unittest.TestCase):
    def test_the_cli_prints_the_resolved_branch(self):
        path = os.path.join(tempfile.mkdtemp(), "event.json")
        with open(path, "w", encoding="utf-8") as handle:
            json.dump({"repository": {"default_branch": "xiaowo-main"}}, handle)
        with patch.object(resolver, "branch_from_api", return_value=None):
            self.assertEqual(resolver.main(["--repository", REPOSITORY, "--event-payload", path]), 0)

    def test_the_cli_fails_closed_when_the_branch_cannot_be_resolved(self):
        with patch.object(resolver, "branch_from_api", return_value=None):
            self.assertEqual(resolver.main(["--repository", REPOSITORY, "--event-payload", ""]), 1)


if __name__ == "__main__":
    unittest.main()
