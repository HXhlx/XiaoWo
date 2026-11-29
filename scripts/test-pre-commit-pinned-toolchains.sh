#!/usr/bin/env bash
set -euo pipefail

# Git hooks export their own repository environment. This fixture creates a
# separate temporary repository, so it must not inherit that hook context.
# Do not pass a caller's repository selection to nested fixture Git commands.
# GIT_NAMESPACE is repository-scoped but absent from Git's local-env-vars list.
GIT_LOCAL_ENV_VARS="$(git rev-parse --local-env-vars)"
for git_env_var in $GIT_LOCAL_ENV_VARS GIT_NAMESPACE; do
  unset "$git_env_var"
done
unset GIT_LOCAL_ENV_VARS git_env_var

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$ROOT/scripts/pre-commit"
TMPDIR="$(mktemp -d)"
cleanup() { rm -rf "$TMPDIR"; }
trap cleanup EXIT

REPO="$TMPDIR/repo"
STUBS="$TMPDIR/stubs"
mkdir -p "$REPO/app/lib" "$REPO/.github/workflows" "$REPO/.github/scripts" "$REPO/scripts" "$STUBS"
git -C "$REPO" init -q
git -C "$REPO" config user.email test@example.com
git -C "$REPO" config user.name test
# The hook gates the fixture repo's commit identity; the author check is not
# what this lane covers, so stub it to always pass.
cat >"$REPO/.github/scripts/check_git_author_identity.py" <<'PY'
#!/usr/bin/env python3
import sys
sys.exit(0)
PY
printf 'jobs:\n  flutter:\n    steps:\n      - uses: subosito/flutter-action@v2\n        with:\n          flutter-version: 9.9.9\n' >"$REPO/.github/workflows/repo-checks.yml"
printf 'void main() {}\n' >"$REPO/app/lib/main.dart"
mkdir -p "$REPO/app/.dart_tool"
printf '{"configVersion": 2, "packages": []}\n' >"$REPO/app/.dart_tool/package_config.json"
git -C "$REPO" add -A
git -C "$REPO" commit -qm base

make_flutter_stub() {
  cat >"$STUBS/flutter" <<STUB
#!/bin/sh
# Mimic Flutter's Git-based SDK-version resolution: a leaked hook GIT_DIR (as in
# a linked worktree) makes the probe report nothing even for a valid install.
if [ -n "\${GIT_DIR:-}" ]; then exit 0; fi
echo "Flutter $1 • channel stable"
STUB
  cat >"$STUBS/dart" <<'STUB'
#!/bin/sh
for f in "$@"; do
  case "$f" in
    *.dart) printf 'DART_FORMATTED\n' >"$f" ;;
  esac
done
STUB
  chmod +x "$STUBS/flutter" "$STUBS/dart"
}

# PATH without the host's formatter toolchains, so a missing-toolchain case
# stays deterministic even where the real tool is installed (stubs shadow it
# elsewhere; here nothing may fall through to the host toolchain). Resolve
# tools outside PATH-manager wrappers: the managed git shim needs realpath and
# dirname on PATH, so prefer the system toolchain like CI's runner has.
minimal_tool() {
  for candidate in "/usr/bin/$1" "/bin/$1" "$(command -v "$1" 2>/dev/null)"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
      return
    fi
  done
  echo "cannot resolve $1 for the minimal PATH fixture" >&2
  exit 1
}
MINIMAL_BIN="$TMPDIR/minimal-bin"
mkdir -p "$MINIMAL_BIN"
for hook_tool in sh git python3 sed grep head xargs cat; do
  ln -s "$(minimal_tool "$hook_tool")" "$MINIMAL_BIN/$hook_tool"
done

run_hook() {
  ( cd "$REPO" && env PATH="$STUBS:$PATH" "$@" sh "$HOOK" )
}

expect_refusal() {
  label="$1"
  shift
  out="$TMPDIR/out.txt"
  if run_hook "$@" >"$out" 2>&1; then
    echo "FAIL: $label — hook exited 0 instead of refusing" >&2
    cat "$out" >&2
    exit 1
  fi
  if ! grep -q "mismatch\|refus\|unresolved" "$out"; then
    echo "FAIL: $label — refusal message is not actionable" >&2
    cat "$out" >&2
    exit 1
  fi
}

# --- Dart: no flutter on PATH must refuse ---
printf 'void main() {  }\n' >"$REPO/app/lib/main.dart"
git -C "$REPO" add app/lib/main.dart
expect_refusal "no flutter toolchain"
test "$(cat "$REPO/app/lib/main.dart")" = "void main() {  }"

# --- Dart: a Flutter version other than the repo pin must refuse ---
make_flutter_stub 8.8.8
expect_refusal "flutter version mismatch"
test "$(cat "$REPO/app/lib/main.dart")" = "void main() {  }"

# --- Dart: the pinned Flutter formats ---
make_flutter_stub 9.9.9
run_hook >/dev/null
grep -q 'DART_FORMATTED' "$REPO/app/lib/main.dart"

# --- Dart: a linked-worktree GIT_DIR must not leak into the flutter probe ---
printf 'void main() {  }\n' >"$REPO/app/lib/main.dart"
git -C "$REPO" add app/lib/main.dart
run_hook GIT_DIR="$REPO/.git" >/dev/null
grep -q 'DART_FORMATTED' "$REPO/app/lib/main.dart"

# --- Dart: without package_config.json the SDK ignores the package language
# version and rewrites whole files, so the hook must refuse ---
mv "$REPO/app/.dart_tool/package_config.json" "$TMPDIR/package_config.json"
printf 'void main() {  }\n' >"$REPO/app/lib/main.dart"
git -C "$REPO" add app/lib/main.dart
expect_refusal "missing app package_config.json"
test "$(cat "$REPO/app/lib/main.dart")" = "void main() {  }"
mv "$TMPDIR/package_config.json" "$REPO/app/.dart_tool/package_config.json"

# --- Merge commit: files staged exactly as the incoming side has them are left
# alone (no reformat, no toolchain refusal); a resolved file is still formatted ---
git -C "$REPO" reset -q --hard
git -C "$REPO" checkout -q -b incoming
mkdir -p "$REPO/desktop/macos/Desktop" "$REPO/desktop/macos/scripts"
printf 'let incoming = 1\n' >"$REPO/desktop/macos/Desktop/Incoming.swift"
printf 'let resolved = 1\n' >"$REPO/desktop/macos/Desktop/Resolved.swift"
printf 'void incoming() {  }\n' >"$REPO/app/lib/incoming.dart"
printf 'void resolved() {  }\n' >"$REPO/app/lib/resolved.dart"
git -C "$REPO" add -A
git -C "$REPO" commit -qm incoming
git -C "$REPO" checkout -q -
printf 'void branch() {}\n' >"$REPO/app/lib/branch.dart"
git -C "$REPO" add -A
git -C "$REPO" commit -qm branch
git -C "$REPO" merge -q --no-commit --no-ff incoming >/dev/null 2>&1
printf 'void resolved() {   }\n' >"$REPO/app/lib/resolved.dart"
git -C "$REPO" add app/lib/resolved.dart
# Unchanged incoming Swift must not require the unavailable macOS toolchain.
run_hook >/dev/null
test "$(cat "$REPO/desktop/macos/Desktop/Incoming.swift")" = "let incoming = 1"
printf 'let resolved = 2\n' >"$REPO/desktop/macos/Desktop/Resolved.swift"
git -C "$REPO" add desktop/macos/Desktop/Resolved.swift
printf '#!/bin/sh\nexit 0\n' >"$STUBS/xcrun"
cat >"$REPO/desktop/macos/scripts/swift-format-wrapper.sh" <<'STUB'
#!/bin/sh
for f in "$@"; do
  case "$f" in *.swift) printf 'SWIFT_FORMATTED\n' >"$f" ;; esac
done
STUB
chmod +x "$STUBS/xcrun" "$REPO/desktop/macos/scripts/swift-format-wrapper.sh"
run_hook >/dev/null
test "$(cat "$REPO/desktop/macos/Desktop/Incoming.swift")" = "let incoming = 1"
test "$(git -C "$REPO" show :desktop/macos/Desktop/Resolved.swift)" = "SWIFT_FORMATTED"
test "$(cat "$REPO/app/lib/incoming.dart")" = "void incoming() {  }"
grep -q 'DART_FORMATTED' "$REPO/app/lib/resolved.dart"
git -C "$REPO" merge --abort
git -C "$REPO" branch -q -D incoming

# --- The Dart hatch leaves staged files untouched and still commits ---
git -C "$REPO" reset -q --hard
printf 'void main() {   }\n' >"$REPO/app/lib/main.dart"
git -C "$REPO" add -A
rm -f "$STUBS/flutter"
run_hook OMI_SKIP_DART_FORMAT=1 >/dev/null
test "$(cat "$REPO/app/lib/main.dart")" = "void main() {   }"

git -C "$REPO" reset -q --hard

# Ordinary Swift edits still require the macOS toolchain.
mkdir -p "$REPO/desktop/macos/Desktop"
printf 'let edited = 1\n' >"$REPO/desktop/macos/Desktop/Edited.swift"
git -C "$REPO" add desktop/macos/Desktop/Edited.swift
if run_hook PATH="$MINIMAL_BIN" >"$TMPDIR/swift-out.txt" 2>&1; then
  echo "FAIL: Swift edit accepted without xcrun" >&2
  exit 1
fi
grep -q 'xcrun not found' "$TMPDIR/swift-out.txt"
test "$(git -C "$REPO" show :desktop/macos/Desktop/Edited.swift)" = "let edited = 1"

echo "pre-commit pinned-toolchain refusal tests passed"
