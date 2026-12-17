#!/usr/bin/env python3
"""Fail closed unless a release proof names the exact checked-out default-branch commit."""

from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass


#: The release branch is the repository's default branch, resolved from the
#: event payload by the caller instead of being hardcoded here. Upstream's
#: default branch is `main`; this fork's is `xiaowo-main`. A gate that only
#: accepts one of them turns every push to the other one red, which is how the
#: release proof failed on every push to xiaowo-main.
#
#: The patterns below stay branch-agnostic: the accepted default-branch ref is
#: built from the resolved branch name at validation time.
SHA_RE = re.compile(r"[0-9a-f]{40}\Z")
CI_EVIDENCE_REF_RE = re.compile(r"refs/heads/ci-evidence/([0-9a-f]{40})\Z")
ZERO_SHA = "0" * 40
#: A branch name as GitHub reports it: it may not start with a dash (git would
#: read it as an option), may not contain whitespace, and may not escape the
#: ref namespace.
BRANCH_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._/-]*\Z")


class ReleaseEligibilityError(ValueError):
    """The workflow context cannot safely identify one release commit."""


@dataclass(frozen=True)
class ReleaseIdentity:
    ref: str
    sha: str
    before: str
    after: str
    checkout_sha: str


def require_full_sha(label: str, value: str) -> None:
    if not SHA_RE.fullmatch(value):
        raise ReleaseEligibilityError(f"{label} must be a full 40-character lowercase hexadecimal SHA")
    if value == ZERO_SHA:
        raise ReleaseEligibilityError(f"{label} must not be the all-zero initial-push sentinel")


def default_branch_ref(default_branch: str) -> str:
    """The head ref that publishes a release proof: the default branch's ref."""
    branch = default_branch.strip()
    if not BRANCH_RE.fullmatch(branch):
        raise ReleaseEligibilityError(f"default branch {default_branch!r} is not a valid branch name")
    return f"refs/heads/{branch}"


def validate(identity: ReleaseIdentity, default_branch: str) -> None:
    """Reject refs and identities that cannot prove one immutable default-branch commit."""

    main_ref = default_branch_ref(default_branch)
    if identity.ref != main_ref:
        evidence = CI_EVIDENCE_REF_RE.fullmatch(identity.ref)
        if evidence is None:
            raise ReleaseEligibilityError(
                f"release eligibility requires ref {main_ref} or refs/heads/ci-evidence/<sha>, got {identity.ref!r}"
            )
        if evidence.group(1) != identity.sha:
            raise ReleaseEligibilityError("ci-evidence ref SHA must equal the release SHA")

    require_full_sha("release SHA", identity.sha)
    require_full_sha("release base SHA", identity.before)
    require_full_sha("event after SHA", identity.after)
    require_full_sha("checkout SHA", identity.checkout_sha)

    if identity.sha != identity.after:
        raise ReleaseEligibilityError("release SHA must equal the push event after SHA")
    if identity.sha != identity.checkout_sha:
        raise ReleaseEligibilityError("release SHA must equal the checked-out SHA")


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ref", required=True)
    parser.add_argument("--sha", required=True)
    parser.add_argument("--before", required=True)
    parser.add_argument("--after", required=True)
    parser.add_argument("--checkout-sha", required=True)
    parser.add_argument(
        "--default-branch",
        required=True,
        help="The repository's default branch; the release ref must name it.",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    identity = ReleaseIdentity(
        ref=args.ref,
        sha=args.sha,
        before=args.before,
        after=args.after,
        checkout_sha=args.checkout_sha,
    )
    try:
        validate(identity, args.default_branch)
    except ReleaseEligibilityError as exc:
        print(f"release eligibility failed: {exc}", file=sys.stderr)
        return 1
    print(f"release eligibility identity verified: sha={identity.sha}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
