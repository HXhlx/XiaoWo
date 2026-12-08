# Phase-one real-device scripts

Reusable helpers from the 2026-12-07 / 2026-12-08 real-device rounds
(`docs/test-plans/2026-12-07-phase1-test-refresh.md`, cases D3–D11). They
read state off an already-installed `com.friend.ios.dev` build; none of them
install, uninstall, clear data or restart a device.

## Prerequisites

- `adb` on `PATH` — the guarded wrapper is expected. It permits the
  read-only `run-as` and `shell` calls these scripts make.
- The app installed and launched at least once in the round under test, so
  `app_flutter/wals.json` exists in the app's private files dir.
- Replace `<serial>` with the exact `adb devices` serial. Never hard-code a
  device into a script or a report.

## Held-backs

- **No `adb uninstall`, `pm clear`, `pm uninstall`, `reboot`.**
- **No `flutter run` / `flutter install` / `flutter drive`** — a signature
  mismatch makes Flutter uninstall first. Use
  `adb -s <serial> install -r <apk>` and stop on
  `INSTALL_FAILED_UPDATE_INCOMPATIBLE`.
- `run-as` is read-only here. Do not write into the app's data dir.
- Signing material (`key.properties`, `*.jks`, `*.keystore`) is never copied
  or read.

## Scripts

### `wal-report.sh <serial> [out.json]`

Dumps `app_flutter/wals.json` over read-only `run-as`, then prints the count
of seals per `status` and the largest gap in seconds between consecutive
WALs (by `timer_start` + `seconds`). The D7/D8 cases use the gap to argue
that recording did not drop audio during upload. The raw dump stays at
`/tmp/wals.json` (or `out.json`) for the evidence dir.

```bash
bash app/tool/real_device/phase1/wal-report.sh <serial> /tmp/wals.json
```

Sample output:

```
total 120 Counter({'synced': 120})
max gap seconds 0
```

A non-zero max gap is evidence, not a failure by itself — report it next to
the window it came from. A missing `wals.json` means the batch path never
ran, or the package name is not `com.friend.ios.dev`.
