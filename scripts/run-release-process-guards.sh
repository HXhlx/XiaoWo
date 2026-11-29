#!/usr/bin/env bash
# Run release-process guards with the repository's locked PyYAML dependency.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=python_env.sh
source "$ROOT_DIR/scripts/python_env.sh"

if ! PYTHON_BIN="$(dev_harness_canonical_python)" \
  || ! "$PYTHON_BIN" -c "import yaml" >/dev/null 2>&1; then
  echo "FAIL: this guard requires a Python >= 3.10 interpreter with PyYAML." >&2
  echo "      Install it with: python3 -m pip install pyyaml (or select one with PYTHON=)." >&2
  exit 1
fi

exec "$PYTHON_BIN" "$ROOT_DIR/.github/scripts/check-release-process-guards.py" "$@"
