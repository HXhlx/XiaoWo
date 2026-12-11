#!/usr/bin/env bash
# Read the app's WAL manifest from a device and summarize gaps.
#
# The phone-mic batch path keeps `app_flutter/wals.json` inside the app's
# private files dir. This dumps it over `run-as` (read-only) and prints the
# seal count per status plus the largest gap between consecutive WALs, which
# is what the D7/D8 cases reason about.
#
# Usage: bash wal-report.sh <serial> [out.json]
#   <serial>  adb device serial, e.g. the phone or tablet under test
#   [out.json]  where to keep the raw dump (default /tmp/wals.json)
#
# Requires: adb on PATH (the guarded wrapper accepts read-only `run-as`).
set -euo pipefail

serial="${1:?usage: wal-report.sh <serial> [out.json]}"
out="${2:-/tmp/wals.json}"

adb -s "$serial" shell "run-as com.friend.ios.dev cat app_flutter/wals.json" >"$out" 2>/dev/null

python3 - "$out" <<'PY'
import json
import sys
from collections import Counter

with open(sys.argv[1], encoding='utf-8') as f:
    data = json.load(f)

wals = sorted(data['wals'], key=lambda x: x['timer_start'])
print('total', len(wals), Counter(x['status'] for x in wals))

cursor = None
max_gap = 0
for w in wals:
    start = w['timer_start']
    end = start + w['seconds']
    if cursor is not None:
        max_gap = max(max_gap, start - cursor)
    cursor = end if cursor is None else max(cursor, end)
print('max gap seconds', max_gap)
PY