#!/usr/bin/env python3
"""Resolve the repository's default branch.

Upstream's default branch is `main`; this fork's is `xiaowo-main`. A CI
script that names `main` either matches nothing here or - worse - reaches into
another repository. The mobile store lane (the daily train and the intraday
rollout watch) must follow the branch this repository actually publishes, so
both dispatchers resolve it here instead of hardcoding a name.

Resolution order, never a guess:

1. the event payload's `repository.default_branch` - every GitHub event
   carries it, `schedule` and `workflow_dispatch` included;
2. the GitHub API for the repository (`gh api repos/<owner>/<repo>`);
3. fail closed.

Both dispatchers take the resolved value as their `--branch`, so the branch a
Codemagic build is requested for and the branch the rollout watch looks for
its gate receipt on are the same string by construction.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path

#: A branch name as GitHub reports it: it may not start with a dash (git would
#: read it as an option), may not contain whitespace, and may not escape the
#: ref namespace.
BRANCH_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._/-]*\Z")


class DefaultBranchError(RuntimeError):
    """The repository's default branch could not be resolved."""


def validate_branch(name: str) -> str:
    """Return the trimmed branch name, or reject it as unusable."""
    branch = name.strip()
    if not BRANCH_RE.fullmatch(branch):
        raise DefaultBranchError(f"{name!r} is not a valid branch name")
    return branch


def branch_from_event_payload(payload_path: str) -> str | None:
    """The event payload's repository.default_branch, when it carries one."""
    if not payload_path:
        return None
    try:
        payload = json.loads(Path(payload_path).read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return None
    if not isinstance(payload, dict):
        return None
    repository = payload.get("repository")
    if not isinstance(repository, dict):
        return None
    branch = repository.get("default_branch")
    if not isinstance(branch, str) or not branch.strip():
        return None
    return branch.strip()


def branch_from_api(repository: str) -> str | None:
    """The repository's default branch from the GitHub API, when reachable."""
    if not repository.strip():
        return None
    try:
        result = subprocess.run(
            ["gh", "api", f"repos/{repository}", "--jq", ".default_branch"],
            capture_output=True,
            text=True,
            check=True,
            timeout=30,
        )
    except (OSError, subprocess.SubprocessError):
        return None
    return result.stdout.strip() or None


def resolve_default_branch(repository: str, *, event_payload_path: str = "") -> str:
    """The repository's default branch, or a refusal to guess one.

    The event payload is consulted first and the API is only reached for when
    the payload carries no usable branch, so a run whose event already names
    the branch never spends an API call.
    """
    candidates = [branch_from_event_payload(event_payload_path)]
    for candidate in candidates:
        if not candidate:
            continue
        try:
            return validate_branch(candidate)
        except DefaultBranchError:
            continue
    api_candidate = branch_from_api(repository)
    if api_candidate:
        try:
            return validate_branch(api_candidate)
        except DefaultBranchError:
            pass
    raise DefaultBranchError(
        f"cannot resolve the default branch of {repository or '<unset repository>'!r}; "
        "refusing to guess a branch name"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--repository",
        default=os.environ.get("GITHUB_REPOSITORY", ""),
        help="The repository whose default branch is resolved (default: GITHUB_REPOSITORY).",
    )
    parser.add_argument(
        "--event-payload",
        default=os.environ.get("GITHUB_EVENT_PATH", ""),
        help="The event payload to read first (default: GITHUB_EVENT_PATH).",
    )
    args = parser.parse_args(argv)
    try:
        branch = resolve_default_branch(args.repository, event_payload_path=args.event_payload)
    except DefaultBranchError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1
    print(branch)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
