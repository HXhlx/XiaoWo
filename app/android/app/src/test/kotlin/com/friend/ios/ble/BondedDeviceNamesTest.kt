package com.friend.ios.ble

import android.Manifest
import android.app.Application
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(application = Application::class, sdk = [35])
class BondedDeviceNamesTest {

    private val adapter: BluetoothAdapter
        get() = BluetoothAdapter.getDefaultAdapter()

    @Before
    fun grantBluetoothConnect() {
        shadowOf(RuntimeEnvironment.getApplication()).grantPermissions(
            Manifest.permission.BLUETOOTH_CONNECT,
        )
    }

    private fun pairedDevice(address: String, name: String?, alias: String? = null): BluetoothDevice {
        val device = adapter.getRemoteDevice(address)
        if (name != null) shadowOf(device).setName(name)
        if (alias != null) shadowOf(device).setAlias(alias)
        return device
    }

    @Test
    fun `a paired device is listed under its mac address`() {
        shadowOf(adapter).setBondedDevices(setOf(pairedDevice("AA:BB:CC:DD:EE:FF", "Omi BEEF")))

        val names = BondedDeviceNames(RuntimeEnvironment.getApplication(), adapter).read()

        assertEquals(mapOf("AA:BB:CC:DD:EE:FF" to "Omi BEEF"), names)
    }

    @Test
    fun `the alias the user set is the name the system shows`() {
        shadowOf(adapter).setBondedDevices(
            setOf(pairedDevice("AA:BB:CC:DD:EE:FF", "Omi BEEF", alias = "我的小蜗")),
        )

        val names = BondedDeviceNames(RuntimeEnvironment.getApplication(), adapter).read()

        assertEquals("我的小蜗", names["AA:BB:CC:DD:EE:FF"])
    }

    @Test
    fun `a paired device without a name contributes nothing`() {
        shadowOf(adapter).setBondedDevices(setOf(pairedDevice("AA:BB:CC:DD:EE:FF", null)))

        val names = BondedDeviceNames(RuntimeEnvironment.getApplication(), adapter).read()

        assertTrue(names.isEmpty())
    }

    @Test
    fun `no paired device yields no names`() {
        shadowOf(adapter).setBondedDevices(emptySet())

        val names = BondedDeviceNames(RuntimeEnvironment.getApplication(), adapter).read()

        assertTrue(names.isEmpty())
    }

    @Test
    fun `a denied lookup yields no names instead of failing`() {
        shadowOf(adapter).setBondedDevices(setOf(pairedDevice("AA:BB:CC:DD:EE:FF", "Omi BEEF")))
        shadowOf(RuntimeEnvironment.getApplication()).denyPermissions(
            Manifest.permission.BLUETOOTH_CONNECT,
        )

        val names = BondedDeviceNames(RuntimeEnvironment.getApplication(), adapter).read()

        assertTrue(names.isEmpty())
    }

    @Test
    fun `a platform without a bluetooth adapter yields no names`() {
        val names = BondedDeviceNames(RuntimeEnvironment.getApplication(), null).read()

        assertTrue(names.isEmpty())
    }
}