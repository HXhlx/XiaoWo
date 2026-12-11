#!/usr/bin/env bash
#
# 小蜗 lane (L2): the full Flutter unit/widget suite under the local-fork
# build defines, minus the upstream-only files that OMI_LOCAL_FORK hides.
#   app/test/fork_lane_exclude.txt   UPSTREAM-ONLY files — never run here.
#   app/test/fork_lane_known_red.txt DEFECT/ENV files — run, expected to fail.
# Anything else that fails fails the lane. The default lane is app/test.sh;
# this runner exists so upstream syncs do not collide with it.
#
# A1 proved --dart-define=OMI_APP_PROFILE=local_dev is accepted but flips
# Env.profile, which fails four env unit tests that assert the production
# profile. The lane therefore runs without it, matching A3's L2 re-run; add it
# by hand only when running a subset that does not assert the profile.

set -euo pipefail

APP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$APP_DIR"

EXCLUDE_FILE="test/fork_lane_exclude.txt"
KNOWN_RED_FILE="test/fork_lane_known_red.txt"
CONCURRENCY="${CONCURRENCY:-4}"

work="$(mktemp -d "${TMPDIR:-/tmp}/xw-fork-lane.XXXXXX")"
trap 'rm -rf "$work"' EXIT

exclude_paths="$work/exclude.txt"
known_red_paths="$work/known-red.txt"
all_paths="$work/all.txt"
lane_paths="$work/lane.txt"
report="$work/report.json"

# Parse a list file into one validated path per line. Every non-blank,
# non-comment line must be "test/....dart  # reason"; the path must exist.
# A malformed line or a missing path exits 2 — a silent skip would hide it.
parse_list() {
  local file="$1" label="$2" raw line reason
  [[ -f "$file" ]] || { echo "ERROR: missing $label list: $file" >&2; return 2; }
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    line="${raw%%#*}"
    if [[ "$raw" == *'#'* ]]; then reason="${raw#*#}"; else reason=""; fi
    line="$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"
    reason="$(printf '%s' "$reason" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')"

    [[ -z "$line" ]] && continue
    if [[ ! "$line" =~ ^test/.*\.dart$ ]]; then
      echo "ERROR: $file: not a test/...dart path: $raw" >&2
      return 2
    fi
    if [[ -z "$reason" ]]; then
      echo "ERROR: $file: missing '# reason' after $line" >&2
      return 2
    fi
    if [[ ! -f "$line" ]]; then
      echo "ERROR: $file: listed path does not exist: $line" >&2
      return 2
    fi
    printf '%s\n' "$line"
  done <"$file"
}

if ! parse_list "$EXCLUDE_FILE" exclude >"$exclude_paths"; then exit 2; fi
if ! parse_list "$KNOWN_RED_FILE" known-red >"$known_red_paths"; then exit 2; fi

find test -type f -name '*_test.dart' | sort >"$all_paths"

declare -A excluded=()
while IFS= read -r p; do excluded["$p"]=1; done <"$exclude_paths"

: >"$lane_paths"
while IFS= read -r p; do
  [[ -n "${excluded[$p]:-}" ]] && continue
  printf '%s\n' "$p" >>"$lane_paths"
done <"$all_paths"

total="$(wc -l <"$all_paths")"
excluded_count="$(wc -l <"$exclude_paths")"
lane_count="$(wc -l <"$lane_paths")"
if [[ "$lane_count" -eq 0 ]]; then
  echo "ERROR: every test file is excluded; nothing to run" >&2
  exit 2
fi
echo "小蜗 lane: $lane_count file(s), $excluded_count excluded of $total"

mapfile -t files <"$lane_paths"

set +e
flutter test \
  --concurrency="$CONCURRENCY" \
  --dart-define=OMI_LOCAL_FORK=true \
  --dart-define=OMI_EMBEDDED_BACKEND=true \
  --file-reporter "json:$report" \
  "${files[@]}"
flutter_status=$?
set -e

if [[ ! -f "$report" ]]; then
  echo "ERROR: flutter test produced no JSON report (exit $flutter_status)" >&2
  exit 2
fi

# Classify failed suites against the known-red list. Exit 0 only when every
# failing file is registered; 1 when any failure is unregistered; 2 when the
# report cannot be read.
python3 - "$report" "$known_red_paths" "$APP_DIR" "$flutter_status" <<'PY'
import json, os, sys

report, known_path, app_dir, status = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
app_dir = os.path.realpath(app_dir)

known = {}
with open(known_path, encoding='utf-8') as f:
    for raw in f:
        raw = raw.strip()
        if not raw:
            continue
        path, _, reason = raw.partition('#')
        known[os.path.normpath(path.strip())] = reason.strip()

suites = {}
test_suite = {}
failing_suites = set()

try:
    with open(report, encoding='utf-8') as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            event = json.loads(line)
            kind = event.get('type')
            if kind == 'suite':
                suites[event['suite']['id']] = event['suite'].get('path')
            elif kind == 'testStart':
                test_suite[event['test']['id']] = event['test'].get('suiteID')
            elif kind == 'testDone' and event.get('result') != 'success':
                suite_id = test_suite.get(event.get('testID'))
                if suite_id is not None:
                    failing_suites.add(suite_id)
except (OSError, ValueError, KeyError) as exc:
    print(f'ERROR: cannot read JSON report: {exc}', file=sys.stderr)
    sys.exit(2)

failed = set()
for suite_id in failing_suites:
    raw = suites.get(suite_id)
    if not raw:
        continue
    real = os.path.realpath(raw)
    rel = os.path.relpath(real, app_dir) if real.startswith(app_dir + os.sep) else real
    failed.add(os.path.normpath(rel))

if not failed:
    if status != 0:
        print(f'ERROR: flutter test exited {status} with no failing suite in the report', file=sys.stderr)
        sys.exit(2)
    print('小蜗 lane: all tests passed')
    sys.exit(0)

unexpected = sorted(f for f in failed if f not in known)
if unexpected:
    print('小蜗 lane: failures outside the known-red list:', file=sys.stderr)
    for path in unexpected:
        print(f'  {path}', file=sys.stderr)
    sys.exit(1)

print('小蜗 lane: only known-red failures (exit 0):')
for path in sorted(failed):
    print(f'  {path}  # {known[path]}')
sys.exit(0)
PY
result=$?

if [[ "$result" -ne 0 ]]; then
  echo "小蜗 lane: FAILED (exit $result)"
  exit "$result"
fi
echo "小蜗 lane: PASS"
exit 0