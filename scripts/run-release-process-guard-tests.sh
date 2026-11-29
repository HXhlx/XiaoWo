#!/usr/bin/env bash
# Run the release-process guard self-tests with the repository's locked pytest dependency.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=python_env.sh
source "$ROOT_DIR/scripts/python_env.sh"

if ! PYTHON_BIN="$(dev_harness_canonical_python)" \
  || ! "$PYTHON_BIN" -c "import pytest, yaml" >/dev/null 2>&1; then
  echo "FAIL: this guard requires a Python >= 3.10 interpreter with PyYAML and pytest." >&2
  echo "      Install them with: python3 -m pip install pyyaml pytest (or select one with PYTHON=)." >&2
  exit 1
fi

exec "$PYTHON_BIN" -m pytest "$ROOT_DIR/.github/scripts/test_check_release_process_guards.py" -q "$@"
