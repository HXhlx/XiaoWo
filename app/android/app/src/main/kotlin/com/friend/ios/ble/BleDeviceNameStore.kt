package com.friend.ios.ble

/**
 * Names a device reported about itself: the GATT Device Name characteristic
 * (0x2A00) of the Generic Access service (0x1800).
 *
 * A device that advertises no name can still name itself once the phone is
 * connected to it. Keeping that name lets the scan list show a real name the
 * next time the device turns up, instead of an "unknown device" label.
 *
 * The store is deliberately free of Android types: it reads and writes through
 * the lambdas it is given, so the naming rules stay unit-testable.
 */
class BleDeviceNameStore(
    private val readAll: () -> Map<String, String>,
    private val write: (String, String) -> Unit,
) {

    /** The remembered name for [deviceId], or null when the device never named itself. */
    fun nameFor(deviceId: String): String? = all()[key(deviceId)]

    /** Every name the app remembers, keyed by device id. */
    fun all(): Map<String, String> = readAll().filterValues { it.isNotBlank() }

    /** Remembers [name] for [deviceId]. A blank name is not remembered. */
    fun remember(deviceId: String, name: String) {
        val trimmed = name.trim()
        if (trimmed.isEmpty()) return
        write(key(deviceId), trimmed)
    }

    private fun key(deviceId: String): String = deviceId.trim().uppercase()

    companion object {
        /** The Generic Access service, which carries the Device Name characteristic. */
        const val GENERIC_ACCESS_SERVICE_UUID = "00001800-0000-1000-8000-00805f9b34fb"

        /** The Device Name characteristic (0x2A00). */
        const val DEVICE_NAME_CHARACTERISTIC_UUID = "00002a00-0000-1000-8000-00805f9b34fb"

        /**
         * Decodes a Device Name value. The characteristic holds a UTF-8 string, not a
         * NUL-terminated one, but some firmware pads it with NUL bytes; those are not
         * part of the name. A value that carries no readable text yields null.
         */
        fun decodeName(value: ByteArray): String? {
            if (value.isEmpty()) return null
            val name = String(value, Charsets.UTF_8).replace("\u0000", "").trim()
            return name.takeIf { it.isNotEmpty() }
        }
    }
}
