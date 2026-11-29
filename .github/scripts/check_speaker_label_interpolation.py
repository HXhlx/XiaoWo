#!/usr/bin/env python3
"""Ratchet raw speaker interpolation in Flutter display code (#23379, Speaker 379 live notes).

Existing storage/routing expressions are compared by fingerprint, not a count:
removing one old expression never buys permission to introduce a different leak.
Display text must use SpeakerNames / diarization_label. Wire fields remain IDs.
The Python backend that shared this ratchet left with the backend tree; the
Flutter half stays because the app renders speaker labels on device.
"""

from __future__ import annotations

import argparse
from collections import Counter
from pathlib import Path
import re
import subprocess
import sys

AUTHORITY = {
    'app/lib/ui/format/speaker_names.dart',
    'app/lib/ui/format/diarization_label.dart',
}
DART_INTERPOLATION = re.compile(
    r'''(?:['"][^'"\n]*\$(?:\{[^}\n]*(?:speakerId|rawForTransport)[^}\n]*\}|speakerId\b)[^'"\n]*['"])'''
)


def findings(path: str, source: str) -> list[tuple[str, int]]:
    if path in AUTHORITY or '/tests/' in path or '/test/' in path:
        return []
    if path.startswith('app/lib/') and path.endswith('.dart') and '/gen/' not in path and '/l10n/' not in path:
        return [
            (match.group(), source.count('\n', 0, match.start()) + 1)
            for match in DART_INTERPOLATION.finditer(source)
        ]
    return []


def regressions(path: str, before: str, after: str) -> list[int]:
    old = Counter(fingerprint for fingerprint, _ in findings(path, before))
    lines = []
    for fingerprint, line in findings(path, after):
        if old[fingerprint]:
            old[fingerprint] -= 1
        else:
            lines.append(line)
    return lines


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--changed-files', required=True)
    parser.add_argument('--base', required=True)
    args = parser.parse_args(argv)
    failures = []
    for path in Path(args.changed_files).read_text().splitlines():
        file = Path(path)
        if not file.is_file() or not path.endswith('.dart'):
            continue
        result = subprocess.run(['git', 'show', f'{args.base}:{path}'], text=True, capture_output=True)
        failures.extend(
            f'{path}:{line}: raw speaker interpolation; use SpeakerNames / diarization_label'
            for line in regressions(path, result.stdout if result.returncode == 0 else '', file.read_text())
        )
    print('\n'.join(failures) if failures else 'OK: no new raw speaker interpolation')
    return int(bool(failures))


if __name__ == '__main__':
    raise SystemExit(main())
