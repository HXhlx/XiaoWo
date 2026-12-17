#!/usr/bin/env python3
"""Resolve the base branch that this checkout compares against.

This fork's default branch is `xiaowo-main`; upstream's is `main`. A hardcoded
`origin/main` is therefore not a base ref here: the fork has no such remote
branch, so every guard that defaulted to it failed to resolve a merge base and
the local pre-push gate aborted before it ran a single check.

Resolve the base from the live checkout instead:

1. an explicit override, when set and non-empty, always wins and is used
   verbatim, so naming a branch this checkout lacks fails loudly at the git
   call that needs it instead of silently diffing against another branch;
2. the branch behind `refs/remotes/<remote>/HEAD`;
3. the first named candidate that exists in this checkout: `origin/xiaowo-main`,
   then `origin/main`.

A CI checkout creates no `refs/remotes/origin/HEAD` symbolic ref, so the named
candidates have to carry the fork there. Upstream keeps its exact prior
behaviour: `origin/HEAD` names `origin/main` there, so `main` is still chosen.

The shell callers (`scripts/pre-push`, `scripts/setup-refresh-main.sh`) use
`scripts/resolve-base-branch`, which mirrors this module;
`scripts/test_base_ref.py` asserts that the two agree.
"""

from __future__ import annotations

import argparse
import os
import subprocess
import sys
from pathlib import Path

#: Environment variable that names the base branch explicitly.
BASE_BRANCH_ENV = "PRE_PUSH_BASE_BRANCH"

#: Branch names to try when the checkout carries no `refs/remotes/<remote>/HEAD`
#: symbolic ref, which is the case for a CI checkout.
DEFAULT_BRANCH_CANDIDATES = ("xiaowo-main", "main")


def _git(root: Path, *args: str) -> str | None:
    """Run git in `root` and return its trimmed output, or None on failure."""
    # A hook can export a different repository selection to child Git commands.
    env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
    result = subprocess.run(
        ["git", "-C", str(root), *args],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        return None
    return result.stdout.strip()


def _ref_exists(root: Path, ref: str) -> bool:
    """Whether `ref` names a commit in this checkout."""
    return _git(root, "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}") is not None


def remote_default_branch(root: Path, remote: str = "origin") -> str | None:
    """The branch `refs/remotes/<remote>/HEAD` points at, if any."""
    target = _git(root, "symbolic-ref", "--short", f"refs/remotes/{remote}/HEAD")
    if not target:
        return None
    prefix = f"{remote}/"
    branch = target[len(prefix) :] if target.startswith(prefix) else target
    return branch or None


def _resolve_source(root: Path, remote: str, override: str) -> tuple[str, str] | None:
    """The (remote, branch) to compare against, or None when unresolvable."""
    explicit = override.strip()
    if explicit:
        return remote, explicit
    branch = remote_default_branch(root, remote)
    if branch and _ref_exists(root, f"refs/remotes/{remote}/{branch}"):
        return remote, branch
    for candidate in DEFAULT_BRANCH_CANDIDATES:
        for source in (remote, "origin"):
            if _ref_exists(root, f"refs/remotes/{source}/{candidate}"):
                return source, candidate
    return None


def resolve_base_branch(
    root: Path,
    *,
    remote: str = "origin",
    override: str = "",
) -> str | None:
    """The branch to compare against, or None when this checkout has none.

    An explicit `override` is used verbatim: naming a branch the checkout does
    not have must fail loudly at the git call that needs it rather than
    silently diffing against a different branch.
    """
    resolved = _resolve_source(root, remote, override)
    return resolved[1] if resolved else None


def resolve_base_ref(
    root: Path,
    *,
    remote: str = "origin",
    override: str | None = None,
) -> str | None:
    """The remote-tracking ref to compare against, or None when unresolved.

    `override` defaults to the `PRE_PUSH_BASE_BRANCH` environment variable, so
    every guard in the family honours the same explicit base.
    """
    if override is None:
        override = os.environ.get(BASE_BRANCH_ENV, "")
    resolved = _resolve_source(root, remote, override)
    if resolved is None:
        return None
    source, branch = resolved
    return f"{source}/{branch}"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path.cwd(), help="Repository root (default: cwd).")
    parser.add_argument("--remote", default="origin", help="Remote whose default branch is resolved (default: origin).")
    parser.add_argument(
        "--override",
        default=None,
        help="Use this branch instead of resolving one (default: the PRE_PUSH_BASE_BRANCH environment variable).",
    )
    parser.add_argument("--ref", action="store_true", help="Print the remote-tracking ref instead of the branch name.")
    args = parser.parse_args(argv)
    root = args.root.resolve()
    override = args.override if args.override is not None else os.environ.get(BASE_BRANCH_ENV, "")
    resolved = _resolve_source(root, args.remote, override)
    if resolved is None:
        print(
            f"cannot resolve the default branch of {args.remote}: no "
            f"refs/remotes/{args.remote}/HEAD and none of "
            f"{', '.join(DEFAULT_BRANCH_CANDIDATES)} exist locally",
            file=sys.stderr,
        )
        return 1
    source, branch = resolved
    print(f"{source}/{branch}" if args.ref else branch)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
