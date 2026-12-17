package com.friend.ios.ble

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BleDeviceNameStoreTest {

    private val written = mutableMapOf<String, String>()

    private fun store() = BleDeviceNameStore(
        readAll = { written.toMap() },
        write = { key, value -> written[key] = value },
    )

    @Test
    fun `a remembered name is found again by the device id`() {
        val store = store()
        store.remember("AA:BB:CC:DD:EE:FF", "Omi BEEF")
        assertEquals("Omi BEEF", store.nameFor("AA:BB:CC:DD:EE:FF"))
    }

    @Test
    fun `the device id is matched whatever its case`() {
        val store = store()
        store.remember("aa:bb:cc:dd:ee:ff", "Omi BEEF")
        assertEquals("Omi BEEF", store.nameFor("AA:BB:CC:DD:EE:FF"))
        assertEquals("Omi BEEF", store.nameFor("aa:bb:cc:dd:ee:ff"))
    }

    @Test
    fun `a device that never named itself has no name`() {
        assertNull(store().nameFor("AA:BB:CC:DD:EE:FF"))
    }

    @Test
    fun `a blank name is not remembered`() {
        val store = store()
        store.remember("AA:BB:CC:DD:EE:FF", "   ")
        assertNull(store.nameFor("AA:BB:CC:DD:EE:FF"))
        assertTrue(store.all().isEmpty())
    }

    @Test
    fun `every remembered name is listed by device id`() {
        val store = store()
        store.remember("AA:BB:CC:DD:EE:FF", "Omi BEEF")
        store.remember("11:22:33:44:55:66", "NotePin")
        assertEquals(setOf("AA:BB:CC:DD:EE:FF", "11:22:33:44:55:66"), store.all().keys)
    }

    @Test
    fun `the device name characteristic is decoded as utf 8`() {
        assertEquals("小蜗", BleDeviceNameStore.decodeName("小蜗".toByteArray(Charsets.UTF_8)))
        assertEquals("Omi BEEF", BleDeviceNameStore.decodeName("Omi BEEF".toByteArray()))
    }

    @Test
    fun `a device name that carries no text is no name`() {
        assertNull(BleDeviceNameStore.decodeName(ByteArray(0)))
        assertNull(BleDeviceNameStore.decodeName("   ".toByteArray()))
    }

    @Test
    fun `a padded device name keeps only its text`() {
        assertEquals("Omi BEEF", BleDeviceNameStore.decodeName("Omi BEEF\u0000".toByteArray()))
        assertEquals("Omi BEEF", BleDeviceNameStore.decodeName("\u0000Omi BEEF\u0000".toByteArray()))
    }
}