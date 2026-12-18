#!/usr/bin/env python3
"""Fixtures for the automatic default-branch release eligibility proof."""

from __future__ import annotations

import importlib.util
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
ROOT = SCRIPT_DIR.parents[1]
CHECKER_PATH = SCRIPT_DIR / "check_release_eligibility.py"
VERIFIER_PATH = SCRIPT_DIR / "verify_release_eligibility.py"


def load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


CHECKER = load_module("check_release_eligibility", CHECKER_PATH)
VERIFIER = load_module("verify_release_eligibility", VERIFIER_PATH)

SHA = "a" * 40
BASE_SHA = "b" * 40
#: Upstream's default branch. The gate must follow whichever default branch
#: the repository actually has, so the fixtures below also exercise a fork
#: whose default branch is xiaowo-main.
DEFAULT_BRANCH = "main"


class ReleaseIdentityTests(unittest.TestCase):
    def identity(self, **overrides: str):
        values = {
            "ref": "refs/heads/main",
            "sha": SHA,
            "before": BASE_SHA,
            "after": SHA,
            "checkout_sha": SHA,
        }
        values.update(overrides)
        return VERIFIER.ReleaseIdentity(**values)

    def test_accepts_exact_main_sha_identity(self) -> None:
        VERIFIER.validate(self.identity(), DEFAULT_BRANCH)

    def test_rejects_non_main_ref(self) -> None:
        with self.assertRaisesRegex(VERIFIER.ReleaseEligibilityError, "refs/heads/main"):
            VERIFIER.validate(self.identity(ref="refs/heads/release"), DEFAULT_BRANCH)

    def test_accepts_the_repository_default_branch_identity(self) -> None:
        """The gate follows the repository's default branch, not a hardcoded name."""
        VERIFIER.validate(self.identity(ref="refs/heads/xiaowo-main"), "xiaowo-main")

    def test_rejects_a_ref_that_is_not_the_repository_default_branch(self) -> None:
        with self.assertRaisesRegex(VERIFIER.ReleaseEligibilityError, "refs/heads/xiaowo-main"):
            VERIFIER.validate(self.identity(ref="refs/heads/main"), "xiaowo-main")

    def test_rejects_a_malformed_default_branch(self) -> None:
        with self.assertRaisesRegex(VERIFIER.ReleaseEligibilityError, "not a valid branch name"):
            VERIFIER.validate(self.identity(ref="refs/heads/main"), "--upload-pack=payload")

    def test_accepts_ci_evidence_ref_matching_the_release_sha(self) -> None:
        VERIFIER.validate(self.identity(ref=f"refs/heads/ci-evidence/{SHA}"), DEFAULT_BRANCH)

    def test_rejects_ci_evidence_ref_that_does_not_match_the_release_sha(self) -> None:
        with self.assertRaisesRegex(VERIFIER.ReleaseEligibilityError, "ci-evidence"):
            VERIFIER.validate(self.identity(ref=f"refs/heads/ci-evidence/{BASE_SHA}"), DEFAULT_BRANCH)

    def test_rejects_ambiguous_or_non_sha_release_identity(self) -> None:
        for value in ("main", "a" * 7, "A" * 40, "0" * 40):
            with self.subTest(value=value), self.assertRaisesRegex(VERIFIER.ReleaseEligibilityError, "release SHA"):
                VERIFIER.validate(self.identity(sha=value), DEFAULT_BRANCH)

    def test_rejects_event_or_checkout_sha_mismatch(self) -> None:
        with self.assertRaisesRegex(VERIFIER.ReleaseEligibilityError, "event after SHA"):
            VERIFIER.validate(self.identity(after="c" * 40), DEFAULT_BRANCH)
        with self.assertRaisesRegex(VERIFIER.ReleaseEligibilityError, "checked-out SHA"):
            VERIFIER.validate(self.identity(checkout_sha="c" * 40), DEFAULT_BRANCH)


class WorkflowContractTests(unittest.TestCase):
    def fixture_root(self) -> Path:
        temp = Path(tempfile.mkdtemp())
        workflow = temp / ".github/workflows/release-eligibility.yml"
        action = temp / ".github/actions/release-eligibility/action.yml"
        verifier = temp / ".github/scripts/verify_release_eligibility.py"
        workflow.parent.mkdir(parents=True)
        action.parent.mkdir(parents=True)
        verifier.parent.mkdir(parents=True)
        shutil.copy2(ROOT / ".github/workflows/release-eligibility.yml", workflow)
        shutil.copy2(ROOT / ".github/actions/release-eligibility/action.yml", action)
        shutil.copy2(ROOT / ".github/scripts/verify_release_eligibility.py", verifier)
        self.addCleanup(shutil.rmtree, temp)
        return temp

    def test_current_workflow_and_action_are_valid(self) -> None:
        self.assertEqual(CHECKER.validate(), [])

    def test_non_main_push_trigger_is_rejected(self) -> None:
        root = self.fixture_root()
        workflow = root / ".github/workflows/release-eligibility.yml"
        workflow.write_text(
            workflow.read_text(encoding="utf-8").replace("branches: [xiaowo-main]", "branches: [development]"),
            encoding="utf-8",
        )
        self.assertIn("release eligibility must trigger only on pushes to main", CHECKER.validate(root))

    def test_path_filter_is_rejected(self) -> None:
        root = self.fixture_root()
        workflow = root / ".github/workflows/release-eligibility.yml"
        workflow.write_text(
            workflow.read_text(encoding="utf-8").replace(
                "branches: [xiaowo-main]", "branches: [xiaowo-main]\n    paths: ['backend/**']"
            ),
            encoding="utf-8",
        )
        self.assertIn(
            "release eligibility must not path-filter or otherwise narrow main pushes", CHECKER.validate(root)
        )

    def test_missing_workflow_dispatch_is_rejected(self) -> None:
        root = self.fixture_root()
        workflow = root / ".github/workflows/release-eligibility.yml"
        workflow.write_text(
            workflow.read_text(encoding="utf-8").replace("  workflow_dispatch:\n", "", 1),
            encoding="utf-8",
        )
        self.assertIn(
            "release eligibility must declare the automatic push trigger and workflow_dispatch",
            CHECKER.validate(root),
        )

    def test_quoted_extra_trigger_is_rejected(self) -> None:
        root = self.fixture_root()
        workflow = root / ".github/workflows/release-eligibility.yml"
        workflow.write_text(
            workflow.read_text(encoding="utf-8").replace("on:\n", "on:\n  'repository_dispatch':\n", 1),
            encoding="utf-8",
        )
        self.assertIn(
            "release eligibility must declare the automatic push trigger and workflow_dispatch",
            CHECKER.validate(root),
        )

    def test_conditional_result_job_is_rejected(self) -> None:
        root = self.fixture_root()
        workflow = root / ".github/workflows/release-eligibility.yml"
        workflow.write_text(
            workflow.read_text(encoding="utf-8").replace(
                "    runs-on: ubuntu-latest", "    if: github.ref == 'refs/heads/main'\n    runs-on: ubuntu-latest"
            ),
            encoding="utf-8",
        )
        self.assertIn(
            "release eligibility result job must not be conditionally skipped or tolerated", CHECKER.validate(root)
        )

    def test_result_job_continue_on_error_is_rejected(self) -> None:
        root = self.fixture_root()
        workflow = root / ".github/workflows/release-eligibility.yml"
        workflow.write_text(
            workflow.read_text(encoding="utf-8").replace(
                "    runs-on: ubuntu-latest", "    continue-on-error: true\n    runs-on: ubuntu-latest"
            ),
            encoding="utf-8",
        )
        self.assertIn(
            "release eligibility result job must not be conditionally skipped or tolerated", CHECKER.validate(root)
        )

    def test_action_invocation_cannot_be_skipped_or_tolerated(self) -> None:
        for field in ("if: github.ref == 'refs/heads/main'", "continue-on-error: true"):
            with self.subTest(field=field):
                root = self.fixture_root()
                workflow = root / ".github/workflows/release-eligibility.yml"
                workflow.write_text(
                    workflow.read_text(encoding="utf-8").replace(
                        "      - name: Verify release eligibility\n        uses:",
                        f"      - name: Verify release eligibility\n        {field}\n        uses:",
                    ),
                    encoding="utf-8",
                )
                self.assertIn(
                    "release eligibility action invocation must not be conditionally skipped or tolerated",
                    CHECKER.validate(root),
                )

    def test_least_privilege_permissions_are_enforced(self) -> None:
        root = self.fixture_root()
        workflow = root / ".github/workflows/release-eligibility.yml"
        workflow.write_text(
            workflow.read_text(encoding="utf-8").replace("  contents: read", "  contents: read\n  actions: write"),
            encoding="utf-8",
        )
        self.assertIn("release eligibility must use only repository contents: read permissions", CHECKER.validate(root))

    def test_ambiguous_workflow_sha_is_rejected(self) -> None:
        root = self.fixture_root()
        workflow = root / ".github/workflows/release-eligibility.yml"
        workflow.write_text(
            workflow.read_text(encoding="utf-8").replace("sha: ${{ github.sha }}", "sha: main"), encoding="utf-8"
        )
        self.assertIn("release eligibility must pass sha as ${{ github.sha }}", CHECKER.validate(root))

    def test_missing_checkout_sha_binding_is_rejected(self) -> None:
        root = self.fixture_root()
        action = root / ".github/actions/release-eligibility/action.yml"
        action.write_text(
            action.read_text(encoding="utf-8").replace(
                "--checkout-sha \"$RELEASE_CHECKOUT_SHA\"", "--checkout-sha main"
            ),
            encoding="utf-8",
        )
        self.assertIn("release identity validator must receive the checkout SHA", CHECKER.validate(root))

    def test_default_branch_must_come_from_the_event_payload(self) -> None:
        root = self.fixture_root()
        workflow = root / ".github/workflows/release-eligibility.yml"
        workflow.write_text(
            workflow.read_text(encoding="utf-8").replace(
                "EVENT_DEFAULT_BRANCH: ${{ github.event.repository.default_branch }}",
                "EVENT_DEFAULT_BRANCH: main",
            ),
            encoding="utf-8",
        )
        self.assertIn(
            "release eligibility must resolve the release branch from the event payload",
            CHECKER.validate(root),
        )

    def test_workflow_must_pass_the_resolved_default_branch_to_the_action(self) -> None:
        root = self.fixture_root()
        workflow = root / ".github/workflows/release-eligibility.yml"
        workflow.write_text(
            workflow.read_text(encoding="utf-8").replace(
                "          default_branch: ${{ steps.default-branch.outputs.branch }}",
                "          default_branch: main",
            ),
            encoding="utf-8",
        )
        self.assertIn(
            "release eligibility must pass the resolved default branch to the canonical action",
            CHECKER.validate(root),
        )

    def test_action_must_forward_the_default_branch_to_the_verifier(self) -> None:
        root = self.fixture_root()
        action = root / ".github/actions/release-eligibility/action.yml"
        action.write_text(
            action.read_text(encoding="utf-8").replace(
                '          --default-branch "$RELEASE_DEFAULT_BRANCH"\n', ""
            ),
            encoding="utf-8",
        )
        self.assertIn(
            "release identity validator must receive the repository's default branch",
            CHECKER.validate(root),
        )

    def test_hardcoded_upstream_default_branch_is_rejected_in_the_workflow(self) -> None:
        root = self.fixture_root()
        workflow = root / ".github/workflows/release-eligibility.yml"
        workflow.write_text(
            workflow.read_text(encoding="utf-8").replace(
                'echo "branch=$branch" >> "$GITHUB_OUTPUT"',
                'echo "branch=$branch" >> "$GITHUB_OUTPUT"\n'
                "          git fetch --no-tags origin +refs/heads/main:refs/remotes/origin/main",
            ),
            encoding="utf-8",
        )
        self.assertIn(
            "release eligibility workflow must resolve the repository's default branch instead of hardcoding "
            "refs/heads/main",
            CHECKER.validate(root),
        )

    def test_hardcoded_upstream_default_branch_is_rejected_in_the_verifier(self) -> None:
        root = self.fixture_root()
        verifier = root / ".github/scripts/verify_release_eligibility.py"
        verifier.write_text(
            verifier.read_text(encoding="utf-8").replace(
                "def validate(identity: ReleaseIdentity, default_branch: str) -> None:",
                'def validate(identity: ReleaseIdentity, default_branch: str = "refs/heads/main") -> None:',
            ),
            encoding="utf-8",
        )
        self.assertIn(
            "release eligibility identity verifier must resolve the repository's default branch instead of hardcoding "
            "refs/heads/main",
            CHECKER.validate(root),
        )

    def test_uv_setup_is_required_and_fail_closed_before_canonical_preflight(self) -> None:
        setup = (
            "    - name: Set up uv for canonical checks\n"
            "      uses: astral-sh/setup-uv@6ee6290f1cbc4156c0bdd66691b2c144ef8df19a\n"
            "      with:\n"
            "        # Exact version resolves locally; an unset version means \"latest\",\n"
            "        # which fetches the astral-sh/versions manifest and has hard-failed\n"
            "        # CI on that network call.\n"
            '        version: "0.11.13"\n\n'
        )
        cases = (
            (
                "missing setup",
                setup,
                "",
                "release eligibility is missing its uv setup step",
            ),
            (
                "unpinned version",
                'version: "0.11.13"',
                'version: "latest"',
                "release eligibility uv setup must pin the uv version",
            ),
            (
                "conditional setup",
                "    - name: Set up uv for canonical checks\n      uses:",
                "    - name: Set up uv for canonical checks\n      if: github.ref == 'refs/heads/main'\n      uses:",
                "release eligibility uv setup step must not be conditionally skipped or tolerated",
            ),
            (
                "setup after preflight",
                setup,
                "",
                "release eligibility must set up uv before the canonical preflight",
            ),
        )
        for name, old, new, expected in cases:
            with self.subTest(case=name):
                root = self.fixture_root()
                action = root / ".github/actions/release-eligibility/action.yml"
                text = action.read_text(encoding="utf-8")
                if name == "setup after preflight":
                    self.assertIn(old, text)
                    uv_start = text.index(old)
                    preflight_start = text.index("    - name: Run canonical deterministic CI preflight")
                    text = text[:uv_start] + text[uv_start + len(old) : preflight_start] + text[preflight_start:] + old
                else:
                    self.assertIn(old, text)
                    text = text.replace(old, new, 1)
                action.write_text(text, encoding="utf-8")
                self.assertIn(expected, CHECKER.validate(root))

    def test_bun_setup_is_required_pinned_and_before_canonical_preflight(self) -> None:
        setup = (
            "    - name: Set up Bun for canonical checks\n"
            "      uses: oven-sh/setup-bun@0c5077e51419868618aeaa5fe8019c62421857d6\n\n"
        )
        cases = (
            ("missing", setup, "", "release eligibility is missing its Bun setup step"),
            (
                "unpinned",
                "uses: oven-sh/setup-bun@0c5077e51419868618aeaa5fe8019c62421857d6",
                "uses: oven-sh/setup-bun@v2",
                "release eligibility Bun setup must use the pinned setup action",
            ),
            (
                "conditional",
                "    - name: Set up Bun for canonical checks\n      uses:",
                "    - name: Set up Bun for canonical checks\n      if: github.ref == 'refs/heads/main'\n      uses:",
                "release eligibility Bun setup step must not be conditionally skipped or tolerated",
            ),
        )
        for name, old, new, expected in cases:
            with self.subTest(case=name):
                root = self.fixture_root()
                action = root / ".github/actions/release-eligibility/action.yml"
                text = action.read_text(encoding="utf-8")
                self.assertIn(old, text)
                action.write_text(text.replace(old, new, 1), encoding="utf-8")
                self.assertIn(expected, CHECKER.validate(root))

        root = self.fixture_root()
        action = root / ".github/actions/release-eligibility/action.yml"
        text = action.read_text(encoding="utf-8")
        self.assertIn(setup, text)
        text = text.replace(setup, "", 1) + setup
        action.write_text(text, encoding="utf-8")
        self.assertIn("release eligibility must set up Bun before the canonical preflight", CHECKER.validate(root))

    def test_python_provisioning_is_required_pinned_and_fail_closed(self) -> None:
        python_setup = (
            "    - name: Set up Python for canonical checks\n"
            "      uses: actions/setup-python@v6\n"
            "      with:\n"
            "        python-version: '3.12'\n\n"
        )
        dependency_step = (
            "    - name: Install canonical check dependencies\n"
            "      shell: bash\n"
            "      run: |\n"
            "        set -euo pipefail\n"
            '        uv pip install --python "$(command -v python3)" pyyaml==6.0.1 python-dotenv pytest==9.0.2\n'
            '        echo "PYTHON=$(command -v python3)" >> "$GITHUB_ENV"\n\n'
        )
        cases = (
            (
                "missing Python setup",
                python_setup,
                "",
                "release eligibility is missing its Python setup step",
            ),
            (
                "unpinned Python setup action",
                "uses: actions/setup-python@v6",
                "uses: actions/setup-python@v5",
                "release eligibility Python setup step must use the pinned setup action",
            ),
            (
                "conditional Python setup",
                "    - name: Set up Python for canonical checks\n      uses:",
                "    - name: Set up Python for canonical checks\n      if: github.ref == 'refs/heads/main'\n      uses:",
                "release eligibility Python setup step must not be conditionally skipped or tolerated",
            ),
            (
                "unpinned Python version",
                "        python-version: '3.12'",
                "        python-version: '3.11'",
                "release eligibility Python setup must pin Python 3.12",
            ),
            (
                "missing dependency installation",
                dependency_step,
                "",
                "release eligibility is missing its Python dependency installation step",
            ),
            (
                "conditional dependency installation",
                "    - name: Install canonical check dependencies\n      shell:",
                "    - name: Install canonical check dependencies\n      if: github.ref == 'refs/heads/main'\n      shell:",
                "release eligibility Python dependency installation step must not be conditionally skipped or tolerated",
            ),
            (
                "unpinned canonical dependencies",
                "pyyaml==6.0.1 python-dotenv pytest==9.0.2",
                "pyyaml python-dotenv pytest",
                "release eligibility Python dependency installation must install the canonical Python packages",
            ),
            (
                "missing PYTHON export",
                '        echo "PYTHON=$(command -v python3)" >> "$GITHUB_ENV"\n',
                "",
                "release eligibility Python dependency installation must export the canonical interpreter as PYTHON",
            ),
            (
                "dependency installation fail open",
                '        set -euo pipefail\n        uv pip install',
                '        set +e\n        uv pip install',
                "release eligibility Python dependency installation step must not contain a shell fail-open path",
            ),
            (
                "dependency installation after preflight",
                dependency_step,
                "",
                "release eligibility must install Python dependencies before the canonical preflight",
            ),
            (
                "Python setup after dependency installation",
                python_setup,
                "",
                "release eligibility must set up Python before installing its dependencies",
            ),
            (
                "uv setup after dependency installation",
                "    - name: Set up uv for canonical checks\n",
                "",
                "release eligibility must set up uv before installing Python dependencies",
            ),
            (
                "preflight bypasses provisioned Python",
                '"$PYTHON" .github/scripts/run_checks.py',
                "python3 .github/scripts/run_checks.py",
                "release eligibility must run the canonical deterministic check runner with the provisioned PYTHON interpreter",
            ),
        )
        for name, old, new, expected in cases:
            with self.subTest(case=name):
                root = self.fixture_root()
                action = root / ".github/actions/release-eligibility/action.yml"
                text = action.read_text(encoding="utf-8")
                self.assertIn(old, text)
                if name == "dependency installation after preflight":
                    text = text.replace(old, "", 1) + old
                elif name == "Python setup after dependency installation":
                    text = text.replace(old, "", 1)
                    preflight_start = text.index("    - name: Run canonical deterministic CI preflight")
                    text = text[:preflight_start] + old + text[preflight_start:]
                elif name == "uv setup after dependency installation":
                    uv_start = text.index("    - name: Set up uv for canonical checks")
                    uv_block_start = text.rfind("    - name: ", 0, uv_start + 1)
                    uv_block_end = text.index("    # The canonical checks", uv_block_start)
                    uv_block = text[uv_block_start:uv_block_end]
                    remaining = text[:uv_block_start] + text[uv_block_end:]
                    preflight_start = remaining.index("    - name: Run canonical deterministic CI preflight")
                    text = remaining[:preflight_start] + uv_block + remaining[preflight_start:]
                else:
                    text = text.replace(old, new, 1)
                action.write_text(text, encoding="utf-8")
                self.assertIn(expected, CHECKER.validate(root))

    def test_critical_action_steps_cannot_be_skipped_or_fail_open(self) -> None:
        cases = (
            (
                "identity condition",
                "    - name: Verify exact main release identity\n      shell:",
                "    - name: Verify exact main release identity\n      if: github.ref == 'refs/heads/main'\n      shell:",
                "release eligibility identity validation step must not be conditionally skipped or tolerated",
            ),
            (
                "identity tolerance",
                "    - name: Verify exact main release identity\n      shell:",
                "    - name: Verify exact main release identity\n      continue-on-error: true\n      shell:",
                "release eligibility identity validation step must not be conditionally skipped or tolerated",
            ),
            (
                "identity fail open",
                'git cat-file -e "${RELEASE_SHA}^{commit}"',
                'git cat-file -e "${RELEASE_SHA}^{commit}" || true',
                "release eligibility identity validation step must not contain a shell fail-open path",
            ),
            (
                "identity alternate fail open",
                'git cat-file -e "${RELEASE_SHA}^{commit}"',
                'git cat-file -e "${RELEASE_SHA}^{commit}" || :',
                "release eligibility identity validation step must not contain a shell fail-open path",
            ),
            (
                "preflight condition",
                "    - name: Run canonical deterministic CI preflight\n      shell:",
                "    - name: Run canonical deterministic CI preflight\n      if: github.ref == 'refs/heads/main'\n      shell:",
                "release eligibility canonical preflight step must not be conditionally skipped or tolerated",
            ),
            (
                "preflight tolerance",
                "    - name: Run canonical deterministic CI preflight\n      shell:",
                "    - name: Run canonical deterministic CI preflight\n      continue-on-error: true\n      shell:",
                "release eligibility canonical preflight step must not be conditionally skipped or tolerated",
            ),
            (
                "preflight fail open",
                "--skip-pr-body-checks",
                "--skip-pr-body-checks || true",
                "release eligibility canonical preflight step must not contain a shell fail-open path",
            ),
            (
                "preflight disables strict errors",
                '        set -euo pipefail\n        "$PYTHON" .github/scripts/run_checks.py',
                '        set -euo pipefail\n        set +e\n        "$PYTHON" .github/scripts/run_checks.py',
                "release eligibility canonical preflight step must not contain a shell fail-open path",
            ),
            (
                "missing ancestry",
                '        git merge-base --is-ancestor "$RELEASE_BEFORE" "$RELEASE_SHA"\n',
                "",
                "release eligibility must require the base SHA to be an ancestor",
            ),
        )
        for name, old, new, expected in cases:
            with self.subTest(case=name):
                root = self.fixture_root()
                action = root / ".github/actions/release-eligibility/action.yml"
                action.write_text(action.read_text(encoding="utf-8").replace(old, new, 1), encoding="utf-8")
                self.assertIn(expected, CHECKER.validate(root))


if __name__ == "__main__":
    unittest.main()
