#!/usr/bin/env bash
# Run the checkout-stall-bounds guard and its self-test with the repository's locked
# PyYAML dependency. Bare python3 on a hosted runner has no PyYAML, so resolve a
# harness interpreter the same way the apt-network-bounds guard does.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=python_env.sh
source "$ROOT_DIR/scripts/python_env.sh"

if ! PYTHON_BIN="$(dev_harness_canonical_python)" \
  || ! "$PYTHON_BIN" -c "import yaml" >/dev/null 2>&1; then
  echo "FAIL: this guard requires a Python >= 3.10 interpreter with PyYAML." >&2
  echo "      Install it with: python -m pip install pyyaml  (or select one with PYTHON=/path/to/python3)" >&2
  exit 1
fi

# The self-test includes a case that runs the guard across every workflow in the
# tree, so this single entry point is both the proof and the enforcement.
exec "$PYTHON_BIN" "$ROOT_DIR/.github/scripts/test_check_workflow_checkout_stall_bounds.py" "$@"
