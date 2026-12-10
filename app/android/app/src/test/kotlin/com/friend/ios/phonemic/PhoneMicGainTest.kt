package com.friend.ios.phonemic

import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Sanity for the D-B6-3 headset capture gain: the pure `amplifyPcm16` helper
 * multiplies PCM16 samples and soft-clips instead of wrapping, and leaves a
 * gain-1 buffer byte-identical (the phone-mic path must allocate/copy nothing).
 */
class PhoneMicGainTest {

    private fun pcm16(vararg samples: Short): ByteArray {
        val buf = ByteBuffer.allocate(samples.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        for (s in samples) buf.putShort(s)
        return buf.array()
    }

    @Test
    fun `gain 1 is a byte-identical no-op`() {
        val src = pcm16(100, -200, 32767, -32768)
        val out = amplifyPcm16(src.copyOf(), 1)
        assertArrayEquals(src, out)
    }

    @Test
    fun `gain multiplies samples and soft-clips instead of wrapping`() {
        val out = amplifyPcm16(pcm16(100, -200, 32767, -32768), 32)
        // 100*32=3200, -200*32=-6400.
        assertEquals(3200, sample(out, 0).toInt())
        assertEquals(-6400, sample(out, 1).toInt())
        // Soft-clip, not wrap: 32767*32 saturates at 32767, -32768*32 at -32768.
        assertEquals(32767, sample(out, 2).toInt())
        assertEquals(-32768, sample(out, 3).toInt())
    }

    private fun sample(pcm: ByteArray, i: Int): Short =
        ByteBuffer.wrap(pcm).order(ByteOrder.LITTLE_ENDIAN).getShort(i * 2)
}
