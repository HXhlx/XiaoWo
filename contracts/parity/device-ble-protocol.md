# Device BLE protocol (Omi-family devices)

Shared wire contract between the Flutter app's native BLE layer (Android
`app/android/app/src/main/kotlin/com/friend/ios/ble/`, iOS `app/ios/Runner/Ble/`), the
macOS desktop (`desktop/macos/Desktop/Sources/Bluetooth/`,
`desktop/macos/Desktop/Sources/Audio/BleAudioProcessor.swift`) and the device firmware.
The Windows desktop has no BLE device layer.

Recovered from the upstream `sdks/device/PROTOCOL.md`, which was the protocol source of
truth for the upstream device SDK packages; those packages are not part of this fork.

## GATT

| Role | UUID |
|------|------|
| Omi service | `19b10000-e8f2-537e-4f6c-d104768a1214` |
| Audio data stream (notify) | `19b10001-e8f2-537e-4f6c-d104768a1214` |
| Audio codec (read) | `19b10002-e8f2-537e-4f6c-d104768a1214` |
| Battery service | `0000180f-0000-1000-8000-00805f9b34fb` |
| Battery level | `00002a19-0000-1000-8000-00805f9b34fb` |

## Settings service (Omi CV1 firmware, upstream `omi/firmware/omi/src/lib/core/transport.c`; firmware is not in this fork)

| Role | UUID | Value |
|------|------|-------|
| Settings service | `19b10010-e8f2-537e-4f6c-d104768a1214` | |
| LED dim ratio (read/write) | `19b10011-e8f2-537e-4f6c-d104768a1214` | 1 byte, 0–100 |
| Mic gain (read/write) | `19b10012-e8f2-537e-4f6c-d104768a1214` | 1 byte, 0–8 |
| Charging status (read/notify) | `19b10013-e8f2-537e-4f6c-d104768a1214` | 1 byte, 0/1 |
| Capture mute (read/write) | `19b10015-e8f2-537e-4f6c-d104768a1214` | 1 byte, 0=capturing, 1=muted |

Capture mute is persisted in NVS (`muted`). Disconnect must not resume capture;
only an explicit unmute (app write or offline double-tap) does. Support is
announced by bit 10 (`0x400`) of the features characteristic
(`19b10021-e8f2-537e-4f6c-d104768a1214`). `19b10014` / bit 9 is allocated to
device name in #13704. These two PRs must preserve both allocations when
combined. The alternative firmware proposal #10604 reuses both UUIDs and
feature bits for different meanings; its protocol must be reconciled before
combining it with these changes.
A write succeeds only after NVS persistence. Storage failure returns ATT
`Unlikely Error` and preserves the last confirmed runtime value. Clients must
await the write and verify readback before confirming the pause/resume locally.

## Codec IDs (first byte of codec characteristic)

| ID | Codec | Firmware |
|----|-------|----------|
| 0 | PCM 16-bit | |
| 1 | PCM 8-bit | |
| 20 / `0x14` | Opus — 160-sample PDM frames (10 ms) @ 100 fps | DevKit (upstream `omi/firmware/devkit/src/config.h`) |
| 21 / `0x15` | Opus FS320 (`opus_fs320`) — 320-sample PDM frames (20 ms) @ 50 fps | Omi CV1 (upstream `omi/firmware/omi/src/lib/core/config.h`) |

Both Opus IDs decode to the same PCM contract; they differ only in frame duration, so a
decoder that assumes 10 ms frames mis-times a CV1 stream. Codec/frame parity source of
truth is the app's `BleAudioCodec` (`app/lib/backend/schema/bt_device/bt_device.dart`).

Default stream assumption: **Opus @ 16 kHz mono**. The `OPUS_FRAME_SAMPLES` = 960
constant the upstream thin SDKs exported is a **decode buffer bound** for `opus_decode`,
not a wire frame size — the wire frame is 160 or 320 samples per the table above.

## Audio packet framing

Notify payload on audio data characteristic:

```
[3-byte header][codec payload...]
```

Clients strip the first **3 bytes** before Opus/PCM decode (macOS
`BleAudioProcessor.swift` `dropFirst(3)`, Android `OmiBackgroundAudioStreamer.kt`
`copyOfRange(3, size)`).

## Sample rate

PCM output: **16-bit little-endian mono @ 16_000 Hz**.

Header size and codec map are firmware-coupled — change here, in every client
implementation, and in the firmware together.
