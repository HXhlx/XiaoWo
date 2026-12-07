#!/usr/bin/env bash
#
# Contract tests for app/tool/test_fork_lane.sh. Uses a fake `flutter` on PATH
# and a throwaway app tree so no real test runs and no repo state is touched.

set -uo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
RUNNER="$ROOT_DIR/tool/test_fork_lane.sh"

failures=0
pass() { echo "  ok   - $1"; }
fail() { echo "  FAIL - $1" >&2; failures=$((failures + 1)); }

[[ -f "$RUNNER" ]] || { echo "FAIL: missing $RUNNER" >&2; exit 1; }

work="$(mktemp -d "${TMPDIR:-/tmp}/xw-fork-lane-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# ---- fixture app tree -------------------------------------------------------
# A fake `flutter` records its argv and writes the JSON report the runner reads.
fixture="$work/app"
mkdir -p "$fixture/tool" "$fixture/test/unit" "$fixture/bin"
cp "$RUNNER" "$fixture/tool/test_fork_lane.sh"

touch "$fixture/test/unit/a_test.dart" "$fixture/test/unit/b_test.dart" "$fixture/test/unit/excluded_test.dart"

printf '%s\n' \
  '# upstream-only files' \
  'test/unit/excluded_test.dart  # upstream billing surface' \
  >"$fixture/test/fork_lane_exclude.txt"
printf '%s\n' \
  '# expected failures' \
  'test/unit/b_test.dart  # ENV fixture defect' \
  >"$fixture/test/fork_lane_known_red.txt"

cat >"$fixture/bin/flutter" <<'FAKE'
#!/usr/bin/env bash
# Fake flutter: consume `test ...`, record argv, emit the scenario's report.
printf '%s\n' "$@" >"$FAKE_ARGV"
report=''
for arg in "$@"; do
  case "$arg" in json:*) report="${arg#json:}";; esac
done
[[ -n "$report" ]] || { echo "fake flutter: no --file-reporter json:<path>" >&2; exit 3; }
emit() {
  printf '%s\n' "{\"type\":\"suite\",\"suite\":{\"id\":0,\"path\":\"$PWD/test/unit/a_test.dart\"}}"
  printf '%s\n' '{"type":"testStart","test":{"id":1,"suiteID":0}}'
  printf '%s\n' "{\"type\":\"testDone\",\"testID\":1,\"result\":\"$1\"}"
  printf '%s\n' "{\"type\":\"suite\",\"suite\":{\"id\":1,\"path\":\"$PWD/test/unit/b_test.dart\"}}"
  printf '%s\n' '{"type":"testStart","test":{"id":2,"suiteID":1}}'
  printf '%s\n' "{\"type\":\"testDone\",\"testID\":2,\"result\":\"$2\"}"
  printf '%s\n' '{"type":"done"}'
}
case "${FAKE_SCENARIO:-pass}" in
  pass) emit success success >"$report"; exit 0 ;;
  knownred) emit success failure >"$report"; exit 1 ;;
  outside) emit failure success >"$report"; exit 1 ;;
  *) echo "fake flutter: unknown scenario $FAKE_SCENARIO" >&2; exit 3 ;;
esac
FAKE
chmod +x "$fixture/bin/flutter"

run_lane() {
  PATH="$fixture/bin:$PATH" FAKE_ARGV="$work/argv" bash "$fixture/tool/test_fork_lane.sh" >"$work/out" 2>"$work/err"
}

# ---- happy path -------------------------------------------------------------
FAKE_SCENARIO=pass run_lane
status=$?
[[ "$status" -eq 0 ]] && pass 'all green exits 0' || fail "all green exited $status: $(cat "$work/err")"
grep -q 'all tests passed' "$work/out" && pass 'prints the pass line' || fail 'missing pass line'

# Excluded file never reached flutter; both defines and concurrency are there.
if grep -qx 'test/unit/excluded_test.dart' "$work/argv"; then
  fail 'excluded file passed to flutter'
else
  pass 'excluded file withheld from flutter'
fi
grep -qx -- '--concurrency=4' "$work/argv" && pass 'default concurrency is 4' || fail 'default concurrency wrong'
grep -qx -- '--dart-define=OMI_LOCAL_FORK=true' "$work/argv" && pass 'local-fork define present' || fail 'local-fork define missing'
grep -qx -- '--dart-define=OMI_EMBEDDED_BACKEND=true' "$work/argv" && pass 'embedded-backend define present' || fail 'embedded-backend define missing'
grep -qx 'test/unit/a_test.dart' "$work/argv" && pass 'non-excluded file passed' || fail 'non-excluded file missing'

CONCURRENCY=2 FAKE_SCENARIO=pass run_lane
grep -qx -- '--concurrency=2' "$work/argv" && pass 'CONCURRENCY override honoured' || fail 'CONCURRENCY override ignored'

# ---- known-red-only failures -----------------------------------------------
FAKE_SCENARIO=knownred run_lane
status=$?
[[ "$status" -eq 0 ]] && pass 'known-red-only failures exit 0' || fail "known-red-only exited $status"
grep -q 'only known-red failures' "$work/out" && pass 'prints the known-red header' || fail 'missing known-red header'
grep -q 'test/unit/b_test.dart' "$work/out" && pass 'lists the known-red file' || fail 'known-red file not listed'

# ---- unregistered failure ---------------------------------------------------
FAKE_SCENARIO=outside run_lane
status=$?
[[ "$status" -eq 1 ]] && pass 'unregistered failure exits 1' || fail "unregistered failure exited $status"
grep -q 'test/unit/a_test.dart' "$work/err" && pass 'names the unregistered file' || fail 'unregistered file not named'

# ---- malformed lists --------------------------------------------------------
bad_fixture() {
  mkdir -p "$work/bad/tool" "$work/bad/test/unit" "$work/bad/bin"
  cp "$RUNNER" "$work/bad/tool/test_fork_lane.sh"
  touch "$work/bad/test/unit/a_test.dart"
  cp "$fixture/bin/flutter" "$work/bad/bin/flutter"
  printf '%s\n' 'test/unit/a_test.dart  # ok' >"$work/bad/test/fork_lane_exclude.txt"
  printf '%s\n' 'nothing' >"$work/bad/test/fork_lane_known_red.txt"
}
run_bad() {
  PATH="$work/bad/bin:$PATH" FAKE_SCENARIO=pass bash "$work/bad/tool/test_fork_lane.sh" >"$work/bad/out" 2>"$work/bad/err"
}

bad_fixture
run_bad
status=$?
[[ "$status" -eq 2 ]] && pass 'malformed path exits 2' || fail "malformed path exited $status"
grep -q 'not a test/' "$work/bad/err" && pass 'malformed path names the line' || fail 'malformed path silent'

bad_fixture
printf '%s\n' 'test/unit/ghost_test.dart  # missing' >"$work/bad/test/fork_lane_known_red.txt"
run_bad
status=$?
[[ "$status" -eq 2 ]] && pass 'missing listed path exits 2' || fail "missing listed path exited $status"
grep -q 'does not exist' "$work/bad/err" && pass 'missing path names the file' || fail 'missing path silent'

bad_fixture
printf '%s\n' 'test/unit/a_test.dart' >"$work/bad/test/fork_lane_known_red.txt"
run_bad
status=$?
[[ "$status" -eq 2 ]] && pass 'missing reason exits 2' || fail "missing reason exited $status"

# ---- report missing ---------------------------------------------------------
# A fake flutter that never writes the report must not look green.
cat >"$fixture/bin/flutter" <<'FAKE'
#!/usr/bin/env bash
exit 1
FAKE
chmod +x "$fixture/bin/flutter"
run_lane
status=$?
[[ "$status" -eq 2 ]] && pass 'missing report exits 2' || fail "missing report exited $status"

echo
if [[ "$failures" -ne 0 ]]; then
  echo "$failures fork-lane test(s) failed"
  exit 1
fi
echo 'test_fork_lane.sh contract holds'