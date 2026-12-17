#!/usr/bin/env python3
"""Hermetic tests for the shared base-branch resolver.

The fork's default branch is `xiaowo-main`; upstream's is `main`. A guard that
defaults to `origin/main` cannot resolve a merge base here, so the local
pre-push gate aborts before it runs a single check. These fixtures pin the
resolution order every guard in the family shares, and assert that the shell
resolver the hooks call agrees with the Python one.
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from git_test_env import clean_git_env

REPOSITORY_ROOT = Path(__file__).resolve().parents[1]
RESOLVER = REPOSITORY_ROOT / "scripts" / "base_ref.py"
SHELL_RESOLVER = REPOSITORY_ROOT / "scripts" / "resolve-base-branch"
sys.path.insert(0, str(REPOSITORY_ROOT / "scripts"))

from base_ref import (  # noqa: E402
    DEFAULT_BRANCH_CANDIDATES,
    resolve_base_branch,
    resolve_base_ref,
)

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

BASH_AVAILABLE = shutil.which("bash") is not None


def git(root: Path, *args: str) -> str:
    result = subprocess.run(
        ["git", "-C", str(root), *GIT_ISOLATION, *args],
        env=clean_git_env(),
        check=True,
        capture_output=True,
        text=True,
        encoding="utf-8",
    )
    return result.stdout.strip()


def make_checkout(root: Path, branches: list[str], head_target: str | None = None) -> Path:
    """A checkout whose remote-tracking refs are exactly `branches`.

    `head_target` names the branch behind `refs/remotes/origin/HEAD`. A CI
    checkout creates no such symbolic ref, which is why the named candidates
    have to carry the fork there.
    """
    root.mkdir(parents=True)
    git(root, "init", "-b", "main")
    git(root, "-c", "user.email=test@example.invalid", "-c", "user.name=Test", "commit", "--allow-empty", "-m", "init")
    for branch in branches:
        git(root, "update-ref", f"refs/remotes/origin/{branch}", "HEAD")
    if head_target:
        git(root, "symbolic-ref", "refs/remotes/origin/HEAD", f"refs/remotes/origin/{head_target}")
    return root


class ResolverFixture(unittest.TestCase):
    """Shared fixture helpers for the resolver tests."""

    def setUp(self) -> None:
        temporary = tempfile.TemporaryDirectory(prefix="omi-base-ref-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        # The resolver honours PRE_PUSH_BASE_BRANCH, and a hook run exports it,
        # so the fixtures must not inherit the caller's base.
        environment = mock.patch.dict(os.environ)
        environment.start()
        self.addCleanup(environment.stop)
        os.environ.pop("PRE_PUSH_BASE_BRANCH", None)

    def env(self) -> dict[str, str]:
        environment = clean_git_env()
        environment.pop("PRE_PUSH_BASE_BRANCH", None)
        return environment

    def shell(self, root: Path, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            ["bash", str(SHELL_RESOLVER), "--remote", "origin", "--override", "", *args],
            cwd=root,
            env=self.env(),
            check=False,
            capture_output=True,
            text=True,
            encoding="utf-8",
        )

    def cli(self, root: Path, *args: str) -> subprocess.CompletedProcess[str]:
        return subprocess.run(
            [sys.executable, str(RESOLVER), "--root", str(root), "--remote", "origin", "--override", "", *args],
            cwd=root,
            env=self.env(),
            check=False,
            capture_output=True,
            text=True,
            encoding="utf-8",
        )


class BaseRefResolutionTests(ResolverFixture):
    def test_fork_checkout_resolves_the_fork_default_branch(self) -> None:
        checkout = make_checkout(self.root / "fork", ["xiaowo-main"], head_target="xiaowo-main")
        self.assertEqual(resolve_base_branch(checkout), "xiaowo-main")
        self.assertEqual(resolve_base_ref(checkout), "origin/xiaowo-main")

    def test_upstream_checkout_keeps_resolving_main(self) -> None:
        checkout = make_checkout(self.root / "upstream", ["main"], head_target="main")
        self.assertEqual(resolve_base_branch(checkout), "main")
        self.assertEqual(resolve_base_ref(checkout), "origin/main")

    def test_checkout_without_head_symref_uses_the_named_candidates(self) -> None:
        fork = make_checkout(self.root / "ci-fork", ["xiaowo-main"])
        upstream = make_checkout(self.root / "ci-upstream", ["main"])
        self.assertEqual(resolve_base_branch(fork), "xiaowo-main")
        self.assertEqual(resolve_base_branch(upstream), "main")

    def test_fork_candidate_wins_over_the_upstream_candidate(self) -> None:
        checkout = make_checkout(self.root / "both", ["xiaowo-main", "main"])
        self.assertEqual(resolve_base_branch(checkout), "xiaowo-main")
        self.assertEqual(DEFAULT_BRANCH_CANDIDATES[0], "xiaowo-main")

    def test_explicit_override_is_used_verbatim(self) -> None:
        checkout = make_checkout(self.root / "override", ["xiaowo-main"], head_target="xiaowo-main")
        self.assertEqual(resolve_base_branch(checkout, override="release/2026-12"), "release/2026-12")
        self.assertEqual(resolve_base_ref(checkout, override="release/2026-12"), "origin/release/2026-12")

    def test_environment_override_is_honoured(self) -> None:
        checkout = make_checkout(self.root / "env", ["xiaowo-main"], head_target="xiaowo-main")
        with mock.patch.dict(os.environ, {"PRE_PUSH_BASE_BRANCH": "release/2026-12"}):
            self.assertEqual(resolve_base_ref(checkout), "origin/release/2026-12")

    def test_a_checkout_without_any_candidate_resolves_nothing(self) -> None:
        checkout = make_checkout(self.root / "empty", [])
        self.assertIsNone(resolve_base_branch(checkout))
        self.assertIsNone(resolve_base_ref(checkout))

    def test_cli_reports_the_resolved_branch_and_ref(self) -> None:
        checkout = make_checkout(self.root / "cli", ["xiaowo-main"], head_target="xiaowo-main")
        branch = self.cli(checkout)
        self.assertEqual(branch.returncode, 0, branch.stderr)
        self.assertEqual(branch.stdout.strip(), "xiaowo-main")
        ref = self.cli(checkout, "--ref")
        self.assertEqual(ref.returncode, 0, ref.stderr)
        self.assertEqual(ref.stdout.strip(), "origin/xiaowo-main")

    def test_cli_fails_loudly_when_nothing_can_be_resolved(self) -> None:
        checkout = make_checkout(self.root / "unresolvable", [])
        result = self.cli(checkout)
        self.assertEqual(result.returncode, 1)
        self.assertIn("cannot resolve", result.stderr)


@unittest.skipUnless(BASH_AVAILABLE, "bash is required to run the shell resolver")
class ShellResolverParityTests(ResolverFixture):
    """The shell resolver the hooks call must agree with the Python one."""

    def assert_resolvers_agree(self, checkout: Path, expected: str) -> None:
        python_branch = resolve_base_branch(checkout)
        python_ref = resolve_base_ref(checkout)
        shell_branch = self.shell(checkout)
        shell_ref = self.shell(checkout, "--ref")
        self.assertEqual(shell_branch.returncode, 0, shell_branch.stderr)
        self.assertEqual(shell_ref.returncode, 0, shell_ref.stderr)
        self.assertEqual(shell_branch.stdout.strip(), python_branch)
        self.assertEqual(shell_ref.stdout.strip(), python_ref)
        self.assertEqual(python_branch, expected)

    def test_shell_resolver_agrees_on_a_fork_checkout(self) -> None:
        checkout = make_checkout(self.root / "fork", ["xiaowo-main"], head_target="xiaowo-main")
        self.assert_resolvers_agree(checkout, "xiaowo-main")

    def test_shell_resolver_agrees_on_an_upstream_checkout(self) -> None:
        checkout = make_checkout(self.root / "upstream", ["main"], head_target="main")
        self.assert_resolvers_agree(checkout, "main")

    def test_shell_resolver_agrees_without_a_head_symref(self) -> None:
        checkout = make_checkout(self.root / "ci", ["xiaowo-main"])
        self.assert_resolvers_agree(checkout, "xiaowo-main")

    def test_shell_resolver_fails_loudly_when_nothing_can_be_resolved(self) -> None:
        checkout = make_checkout(self.root / "unresolvable", [])
        shell_branch = self.shell(checkout)
        self.assertEqual(shell_branch.returncode, 1)
        self.assertIn("cannot resolve", shell_branch.stderr)


if __name__ == "__main__":
    unittest.main()
