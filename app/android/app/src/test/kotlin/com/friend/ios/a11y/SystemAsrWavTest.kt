package com.friend.ios.a11y

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

/**
 * JVM tests for the WAV->PCM parse in SystemAsrPlugin.kt: the container must
 * be walked chunk by chunk (fmt / data / arbitrary extras like LIST), not
 * assumed to be the canonical 44-byte layout.
 */
class SystemAsrWavTest {

    private fun fmtChunk(channels: Int, rate: Int): ByteArray =
        ByteBuffer.allocate(16).order(ByteOrder.LITTLE_ENDIAN).apply {
            putShort(1.toShort()) // audio format: PCM
            putShort(channels.toShort())
            putInt(rate)
            putInt(rate * channels * 2) // byte rate
            putShort((channels * 2).toShort()) // block align
            putShort(16.toShort()) // bits per sample
        }.array()

    private fun riff(vararg chunks: Pair<String, ByteArray>): ByteArray {
        val bodySize = chunks.sumOf { (_, b) -> 8 + b.size + (b.size and 1) }
        val buf = ByteBuffer.allocate(12 + bodySize).order(ByteOrder.LITTLE_ENDIAN)
        buf.put("RIFF".toByteArray(Charsets.US_ASCII))
        buf.putInt(4 + bodySize)
        buf.put("WAVE".toByteArray(Charsets.US_ASCII))
        for ((id, b) in chunks) {
            buf.put(id.toByteArray(Charsets.US_ASCII))
            buf.putInt(b.size)
            buf.put(b)
            if (b.size and 1 == 1) buf.put(0) // chunks are word-aligned
        }
        return buf.array()
    }

    @Test fun `canonical 44 byte header parses fmt and data`() {
        val payload = ByteArray(64) { it.toByte() }
        val wav = riff("fmt " to fmtChunk(1, 16_000), "data" to payload)
        assertEquals(44 + 64, wav.size) // 44 header bytes, then the payload
        val pcm = pcmOf(wav)
        assertEquals(1, pcm.channels)
        assertEquals(16_000, pcm.sampleRate)
        assertEquals(44, pcm.dataOffset)
        assertEquals(64, pcm.dataLength)
        assertArrayEquals(payload, pcm.bytes)
    }

    @Test fun `stereo 44100 header carries both channels and rate`() {
        val payload = ByteArray(96) { (it * 3).toByte() }
        val wav = riff("fmt " to fmtChunk(2, 44_100), "data" to payload)
        val pcm = pcmOf(wav)
        assertEquals(2, pcm.channels)
        assertEquals(44_100, pcm.sampleRate)
        assertEquals(96, pcm.dataLength)
        assertArrayEquals(payload, pcm.bytes)
    }

    @Test fun `non canonical header with a LIST chunk still finds data`() {
        val payload = ByteArray(32) { (it * 7).toByte() }
        val wav = riff(
            "LIST" to ByteArray(26) { 0x55.toByte() },
            "fmt " to fmtChunk(1, 24_000),
            "data" to payload,
        )
        // 12 (RIFF/WAVE) + 8+26 (LIST) + 8+16 (fmt) + 8 (data header) = 78
        val pcm = pcmOf(wav)
        assertEquals(1, pcm.channels)
        assertEquals(24_000, pcm.sampleRate)
        assertEquals(78, pcm.dataOffset)
        assertEquals(32, pcm.dataLength)
        assertArrayEquals(payload, pcm.bytes)
    }

    @Test fun `odd sized chunk keeps the walk word aligned`() {
        val payload = ByteArray(16) { 0x11.toByte() }
        val wav = riff(
            "junk" to ByteArray(5), // odd size: one pad byte follows
            "fmt " to fmtChunk(1, 8_000),
            "data" to payload,
        )
        val pcm = pcmOf(wav)
        assertEquals(8_000, pcm.sampleRate)
        assertEquals(16, pcm.dataLength)
        assertArrayEquals(payload, pcm.bytes)
    }

    @Test fun `bare PCM without a RIFF header is 16k mono`() {
        val raw = ByteArray(50) { it.toByte() }
        val pcm = pcmOf(raw)
        assertEquals(1, pcm.channels)
        assertEquals(16_000, pcm.sampleRate)
        assertEquals(0, pcm.dataOffset)
        assertEquals(50, pcm.dataLength)
        assertArrayEquals(raw, pcm.bytes)
    }
}
