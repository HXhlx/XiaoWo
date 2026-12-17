package com.friend.ios.ble

/**
 * Scan-time naming shared with the manufacturer-data fallback in `OmiBleManager`.
 *
 * `ScanResult.device.name` is often empty until the phone has connected once, while
 * NotePin S puts "NotePin" only in the advertisement (#18705). Android's
 * `ScanRecord.getManufacturerSpecificData(id)` already strips the 16-bit id, so the
 * payload starts at index 0. Mirrors iOS (`OmiBleDiscoveryNaming`) and macOS discovery.
 */
const val PLAUD_MANUFACTURER_ID = 93

const val NOTE_PIN_FALLBACK_NAME = "NotePin"

private val NOTE_PIN_PAYLOAD = byteArrayOf(0x04, 0x56, 0xCF.toByte(), 0x00)

fun isNotePinAdvertisement(manufacturerData: ByteArray?): Boolean {
    if (manufacturerData == null || manufacturerData.size < NOTE_PIN_PAYLOAD.size) return false
    return manufacturerData.copyOfRange(0, NOTE_PIN_PAYLOAD.size).contentEquals(NOTE_PIN_PAYLOAD)
}

/**
 * Resolve the scan-time name.
 *
 * The sources, strongest first:
 *  1. [bondedName] — the name the OS shows for a device it is paired with. That is
 *     the alias the user set in the system Bluetooth settings, so it is the one name
 *     the user recognises.
 *  2. [advertisedName] — the name the advertisement itself carries.
 *  3. [cachedName] — the name the OS remembers for the remote device.
 *  4. [persistedName] — the Device Name (0x2A00) an earlier connection read from the
 *     device, kept for a device that advertises no name at all.
 *  5. the NotePin manufacturer-data fallback.
 *
 * An empty string means the device stayed nameless; the list then shows a friendly
 * "unknown device" label rather than a bare identifier.
 */
fun discoveredPeripheralName(
    advertisedName: String?,
    cachedName: String?,
    manufacturerData: ByteArray?,
    bondedName: String? = null,
    persistedName: String? = null,
): String {
    bondedName?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
    advertisedName?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
    cachedName?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
    persistedName?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
    if (isNotePinAdvertisement(manufacturerData)) return NOTE_PIN_FALLBACK_NAME
    return ""
}
