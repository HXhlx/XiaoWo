package com.friend.ios.ble

import android.Manifest
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import androidx.core.content.ContextCompat

/**
 * The names the OS shows for the devices it is paired with, keyed by MAC address.
 *
 * The system Bluetooth settings show the alias the user set, so this is the name the
 * user recognises — the one the app should show for a device the phone is paired with.
 *
 * Every failure degrades to "no names": a platform that denies the lookup, or a
 * paired device without a name, contributes nothing and the scan keeps its own
 * priority.
 */
class BondedDeviceNames(
    private val context: Context,
    private val adapter: BluetoothAdapter?,
) {

    /** The name the system shows for every paired device, keyed by uppercase MAC. */
    fun read(): Map<String, String> {
        val adapter = adapter ?: return emptyMap()
        if (!hasBluetoothConnectPermission()) return emptyMap()
        return try {
            adapter.bondedDevices.mapNotNull { device ->
                val name = systemDeviceName(device) ?: return@mapNotNull null
                device.address.uppercase() to name
            }.toMap()
        } catch (e: SecurityException) {
            Log.w(TAG, "Paired device names unavailable: ${e.message}")
            emptyMap()
        } catch (e: Exception) {
            Log.w(TAG, "Paired device names failed: ${e.message}")
            emptyMap()
        }
    }

    /** The name the system shows: the alias the user set, else the remote device name. */
    private fun systemDeviceName(device: BluetoothDevice): String? {
        val alias = try {
            device.alias
        } catch (e: SecurityException) {
            null
        }
        val remoteName = try {
            device.name
        } catch (e: SecurityException) {
            null
        }
        return listOfNotNull(alias, remoteName)
            .map { it.trim() }
            .firstOrNull { it.isNotEmpty() }
    }

    private fun hasBluetoothConnectPermission(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return true
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.BLUETOOTH_CONNECT
        ) == PackageManager.PERMISSION_GRANTED
    }

    companion object {
        private const val TAG = "OmiBle"
    }
}