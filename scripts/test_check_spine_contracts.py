#!/usr/bin/env python3
"""Hermetic tests for the spine fork-retirement exemptions.

小蜗 fork 的提交 ac6cdbdbff 删除了 Python 后端：它改写了不可变的
``contracts/spine/revision-scope.json``，并从 ``contracts/spine/files.json``
注销了 ``backend/testing/e2e/test_client_compat_replay.py``。本文件验证
``check_spine_contracts`` 只在有对应「重新固定 / 注销」记录、且条件恰好满足时
放行这两处；其它规则一条不放宽，记录本身不可改。
"""

from __future__ import annotations

import hashlib
import importlib.machinery
import importlib.util
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from git_test_env import clean_git_env

REPOSITORY_ROOT = Path(__file__).resolve().parents[1]
CHECKER = REPOSITORY_ROOT / "scripts" / "check_spine_contracts.py"
LOADER = importlib.machinery.SourceFileLoader("check_spine_contracts", str(CHECKER))
SPEC = importlib.util.spec_from_loader(LOADER.name, LOADER)
assert SPEC and SPEC.loader
MOD = importlib.util.module_from_spec(SPEC)
sys.modules[SPEC.name] = MOD
SPEC.loader.exec_module(MOD)

GIT_ISOLATION = [
    "-c",
    "core.hooksPath=/dev/null",
    "-c",
    "commit.gpgsign=false",
    "-c",
    "maintenance.auto=false",
    "-c",
    "gc.auto=0",
]

FULL_SHA = "ac6cdbdbfff9cfe7e4830f864d2ed664ed987c53"
SCOPE_PATH = "contracts/spine/revision-scope.json"
REGISTRY_PATH = "contracts/spine/files.json"
RECORD_PATH = "contracts/spine/fork-retirements.json"
BACKEND_PATH = "backend/testing/e2e/test_client_compat_replay.py"

SCOPE_A = '{"version":1}\n'
SCOPE_B = '{"version":1,"oracle_paths":["app/AGENTS.md"]}\n'
SCOPE_C = '{"version":1,"oracle_paths":["app/AGENTS.md","app/lib/main.dart"]}\n'
REGISTRY_WITH_BACKEND = json.dumps({BACKEND_PATH: "V1"}) + "\n"
REGISTRY_WITHOUT_BACKEND = "{}\n"

REASON = "fork removed the Python backend"


def digest(text: str) -> str:
    return hashlib.sha256(text.encode()).hexdigest()


def record_document(scope_text: str = SCOPE_B) -> dict:
    return {
        "reason_commit": FULL_SHA,
        "retirements": [
            {
                "kind": "repinned_definition",
                "commit": FULL_SHA,
                "path": SCOPE_PATH,
                "reason": REASON,
                "sha256": digest(scope_text),
            },
            {
                "kind": "unregistered_path",
                "commit": FULL_SHA,
                "path": BACKEND_PATH,
                "reason": REASON,
            },
        ],
    }


def git(root: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(
        ["git", *GIT_ISOLATION, *args],
        cwd=root,
        check=False,
        text=True,
        capture_output=True,
        env=clean_git_env(),
    )
    if check and result.returncode:
        raise AssertionError(f"git {args} failed: {result.stderr}")
    return result


class SpineForkRetirementTest(unittest.TestCase):
    """Build a minimal disposable spine repo and assert the retirement handling."""

    def setUp(self) -> None:
        self._tmp = tempfile.mkdtemp()
        self._root = Path(self._tmp)
        git(self._root, "init", "-q", "-b", "main")
        git(self._root, "config", "user.email", "spine@example.test")
        git(self._root, "config", "user.name", "Spine Test")

    def tearDown(self) -> None:
        shutil.rmtree(self._tmp, ignore_errors=True)

    def _write(self, rel: str, text: str) -> None:
        path = self._root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def _base_commit(self) -> str:
        # Base tree: registry still carries the backend path, scope is the
        # original immutable definition (introduction commit).
        self._write(REGISTRY_PATH, REGISTRY_WITH_BACKEND)
        self._write(SCOPE_PATH, SCOPE_A)
        git(self._root, "add", "-A")
        git(self._root, "commit", "-qm", "base")
        return git(self._root, "rev-parse", "HEAD").stdout.strip()

    def _apply_header_commit(
        self,
        *,
        scope_text: str = SCOPE_B,
        backend_present: bool = False,
        record: bool = False,
        record_text: str | None = None,
        record_committed: bool = True,
    ) -> None:
        # Head tree: registry drops the backend path, scope changes (as the
        # fork backend removal did), optionally re-creating the backend file.
        self._write(REGISTRY_PATH, REGISTRY_WITHOUT_BACKEND)
        self._write(SCOPE_PATH, scope_text)
        if backend_present:
            self._write(BACKEND_PATH, "def main() -> None: ...\n")
        if record:
            self._write(RECORD_PATH, record_text if record_text is not None else json.dumps(record_document(scope_text)))
            if record_committed:
                git(self._root, "add", "-A")
                git(self._root, "commit", "-qm", "add fork-retirement record")

    def _check(self, base: str) -> list[str]:
        return MOD.check(root=self._root, base_ref=base)

    def test_no_record_reports_both_errors(self) -> None:
        base = self._base_commit()
        self._apply_header_commit()
        problems = self._check(base)
        self.assertTrue(
            any("committed definition is immutable" in p for p in problems),
            f"expected immutable scope error in {problems}",
        )
        self.assertTrue(
            any("existing registry entry changed/deleted" in p and BACKEND_PATH in p for p in problems),
            f"expected registry deletion error in {problems}",
        )

    def test_record_clears_both_errors(self) -> None:
        base = self._base_commit()
        self._apply_header_commit(record=True)
        self.assertEqual(self._check(base), [])

    def test_wrong_scope_sha_still_fails(self) -> None:
        base = self._base_commit()
        # Record pins SCOPE_B, but the tree holds SCOPE_C.
        self._apply_header_commit(
            scope_text=SCOPE_C, record=True, record_text=json.dumps(record_document(SCOPE_B))
        )
        problems = self._check(base)
        self.assertTrue(
            any("committed definition is immutable" in p for p in problems),
            f"expected immutable scope error in {problems}",
        )

    def test_wrong_record_sha_fails(self) -> None:
        base = self._base_commit()
        doc = record_document()
        doc["retirements"][0]["sha256"] = "0" * 64
        self._apply_header_commit(record=True, record_text=json.dumps(doc))
        problems = self._check(base)
        self.assertTrue(
            any("committed definition is immutable" in p for p in problems),
            f"expected immutable scope error in {problems}",
        )

    def test_deregistered_file_still_present_fails(self) -> None:
        base = self._base_commit()
        self._apply_header_commit(record=True, backend_present=True)
        problems = self._check(base)
        self.assertTrue(
            any("existing registry entry changed/deleted" in p and BACKEND_PATH in p for p in problems),
            f"expected registry deletion error in {problems}",
        )

    def test_edited_record_is_rejected(self) -> None:
        base = self._base_commit()
        self._apply_header_commit(record=True)
        # Editing an already-committed record must fail, never silently pass.
        self._write(RECORD_PATH, json.dumps(record_document()).replace(REASON, REASON + " edited"))
        with self.assertRaises(ValueError) as ctx:
            self._check(base)
        self.assertIn("immutable", str(ctx.exception))

    def test_reordered_record_is_rejected(self) -> None:
        # An append (existing prefix preserved) is tolerated so a future commit
        # can add a new retirement; reordering is not.
        base = self._base_commit()
        self._apply_header_commit(record=True)
        doc = record_document()
        doc["retirements"].reverse()
        self._write(RECORD_PATH, json.dumps(doc))
        with self.assertRaises(ValueError) as ctx:
            self._check(base)
        self.assertIn("immutable", str(ctx.exception))


ORACLE_PATH = "app/test/spine/c1_oracle_test.dart"
ORACLE_BEFORE = "import 'package:flutter_test/flutter_test.dart';\n\nvoid main() {}\n"
ORACLE_AFTER = "import 'package:flutter_test/flutter_test.dart';\nimport 'package:omi/location_types.dart';\n\nvoid main() {}\n"


class SpineRevisedOracleTest(unittest.TestCase):
    """A fork-forced import rewrite of a protected oracle needs an exact record."""

    def setUp(self) -> None:
        self._tmp = tempfile.mkdtemp()
        self._root = Path(self._tmp)
        git(self._root, "init", "-q", "-b", "main")
        git(self._root, "config", "user.email", "spine@example.test")
        git(self._root, "config", "user.name", "Spine Test")

    def tearDown(self) -> None:
        shutil.rmtree(self._tmp, ignore_errors=True)

    def _write(self, rel: str, text: str) -> None:
        path = self._root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")

    def _commit(self, message: str) -> str:
        git(self._root, "add", "-A")
        git(self._root, "commit", "-qm", message)
        return git(self._root, "rev-parse", "HEAD").stdout.strip()

    def _doc(self, *, before: str = ORACLE_BEFORE, after: str = ORACLE_AFTER) -> dict:
        return {
            "reason_commit": FULL_SHA,
            "retirements": [
                {
                    "kind": "revised_oracle",
                    "commit": FULL_SHA,
                    "path": ORACLE_PATH,
                    "before": digest(before),
                    "after": digest(after),
                    "reason": "dependency removal requires the import rewrite",
                }
            ],
        }

    def _base(self) -> str:
        self._write(REGISTRY_PATH, json.dumps({ORACLE_PATH: "C1"}) + "\n")
        self._write(SCOPE_PATH, SCOPE_A)
        self._write(ORACLE_PATH, ORACLE_BEFORE)
        return self._commit("base")

    def _revise(self, *, record: dict | None = None) -> None:
        self._write(ORACLE_PATH, ORACLE_AFTER)
        if record is not None:
            self._write(RECORD_PATH, json.dumps(record))

    def test_import_rewrite_without_record_fails(self) -> None:
        base = self._base()
        self._revise()
        problems = MOD.check(root=self._root, base_ref=base)
        self.assertTrue(any("only pending-marker removal allowed" in p for p in problems), problems)

    def test_exact_record_clears_the_error(self) -> None:
        base = self._base()
        self._revise(record=self._doc())
        self.assertEqual(MOD.check(root=self._root, base_ref=base), [])

    def test_wrong_after_still_fails(self) -> None:
        base = self._base()
        self._revise(record=self._doc(after=ORACLE_BEFORE))
        problems = MOD.check(root=self._root, base_ref=base)
        self.assertTrue(any("only pending-marker removal allowed" in p for p in problems), problems)

    def test_wrong_before_still_fails(self) -> None:
        base = self._base()
        self._revise(record=self._doc(before=ORACLE_AFTER))
        problems = MOD.check(root=self._root, base_ref=base)
        self.assertTrue(any("only pending-marker removal allowed" in p for p in problems), problems)


if __name__ == "__main__":
    unittest.main()