package com.friend.ios.ble

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class OmiBleDiscoveryNamingTest {

    private val notePin = byteArrayOf(0x04, 0x56, 0xCF.toByte(), 0x00)

    @Test
    fun `note pin payload is recognised`() {
        assertTrue(isNotePinAdvertisement(notePin))
    }

    @Test
    fun `missing short or different payloads are rejected`() {
        assertFalse(isNotePinAdvertisement(null))
        assertFalse(isNotePinAdvertisement(byteArrayOf(0x04, 0x56, 0xCF.toByte())))
        assertFalse(isNotePinAdvertisement(byteArrayOf(0x04, 0x56, 0xCF.toByte(), 0x01)))
        assertFalse(isNotePinAdvertisement(byteArrayOf(0x00, 0x00, 0x00, 0x00)))
    }

    @Test
    fun `advertised name wins and is trimmed`() {
        assertEquals("NotePin S", discoveredPeripheralName("  NotePin S  ", "cached", notePin))
        assertEquals("NotePin S", discoveredPeripheralName("NotePin S", null, null))
    }

    @Test
    fun `blank advertised name falls back to cached then note pin`() {
        assertEquals("cached", discoveredPeripheralName("   ", "cached", notePin))
        assertEquals("cached", discoveredPeripheralName(null, "cached", null))
        assertEquals("NotePin", discoveredPeripheralName(null, null, notePin))
        assertEquals("NotePin", discoveredPeripheralName("", "  ", notePin))
    }

    @Test
    fun `unnamed non-note-pin peripheral stays empty`() {
        assertEquals("", discoveredPeripheralName(null, null, null))
        assertEquals("", discoveredPeripheralName(null, null, byteArrayOf(0x01, 0x02, 0x03, 0x04)))
    }

    // ── The name the system shows for a paired device ──

    @Test
    fun `the system name of a paired device wins over every other source`() {
        assertEquals(
            "小蜗",
            discoveredPeripheralName(
                advertisedName = "NotePin S",
                cachedName = "cached",
                manufacturerData = notePin,
                bondedName = "小蜗",
                persistedName = "persisted",
            ),
        )
    }

    @Test
    fun `the system name of a paired device is trimmed`() {
        assertEquals("小蜗", discoveredPeripheralName(null, null, null, bondedName = "  小蜗  "))
    }

    @Test
    fun `a blank system name falls back to the advertised name`() {
        assertEquals("NotePin S", discoveredPeripheralName("NotePin S", "cached", notePin, bondedName = "   "))
        assertEquals("NotePin S", discoveredPeripheralName("NotePin S", "cached", notePin, bondedName = null))
    }

    @Test
    fun `the advertised name wins over the cached name when nothing is paired`() {
        assertEquals("advertised", discoveredPeripheralName("advertised", "cached", null))
    }

    @Test
    fun `the cached name wins over a name the device reported over gatt`() {
        assertEquals("cached", discoveredPeripheralName(null, "cached", null, persistedName = "persisted"))
    }

    @Test
    fun `a name the device reported over gatt wins over the note pin fallback`() {
        assertEquals("persisted", discoveredPeripheralName(null, null, notePin, persistedName = "persisted"))
    }

    @Test
    fun `the note pin fallback still fills an otherwise empty name`() {
        assertEquals("NotePin", discoveredPeripheralName(null, null, notePin))
        assertEquals("NotePin", discoveredPeripheralName("", "  ", notePin, bondedName = "", persistedName = ""))
    }

    @Test
    fun `a device nothing is known about stays nameless so the list can label it`() {
        assertEquals("", discoveredPeripheralName(null, null, null))
        assertEquals("", discoveredPeripheralName(null, null, null, bondedName = "", persistedName = "  "))
    }
}