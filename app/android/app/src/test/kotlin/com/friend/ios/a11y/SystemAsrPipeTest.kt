package com.friend.ios.a11y

import android.os.ParcelFileDescriptor
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Lifecycle of the EXTRA_AUDIO_SOURCE pipe (real-device crash D-B6c-1).
 *
 * `SpeechRecognizer.startListening` only queues a start message: the service
 * serialises the intent, and with it this read end, into a Parcel when it
 * handles the message — after startListening returns. The read end must
 * therefore stay open past the start call and be closed only when the
 * recognition ends; closing it at start return raced the parcel write and
 * killed the app with `RuntimeException: Bad file descriptor`.
 *
 * A closed Robolectric [ParcelFileDescriptor] makes `getFd()` throw
 * "Already closed", which is how "still open" is asserted here without a device.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [36], manifest = Config.NONE)
class SystemAsrPipeTest {

    private fun <T> open(of: () -> T): Boolean = runCatching(of).isSuccess

    @Test
    fun `the read end stays open after startListening and closes when recognition ends`() {
        val pipe = ParcelFileDescriptor.createPipe()
        val audio = SystemAsrAudioPipe(pipe[0], ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]))

        // startListening returned; the recognizer's handler has not written the
        // intent yet. The read end must still be usable at that moment.
        audio.start { /* startListening returns immediately */ }
        assertTrue("read end must outlive startListening", open { pipe[0].fd })

        // Recognition ended (results/error/cancel/timeout): only now is it safe.
        audio.closeBoth()
        assertThrows(IllegalStateException::class.java) { pipe[0].fd }
        assertThrows(IllegalStateException::class.java) { pipe[1].fd }
    }

    @Test
    fun `closing the write end does not disturb the read end mid-session`() {
        val pipe = ParcelFileDescriptor.createPipe()
        val audio = SystemAsrAudioPipe(pipe[0], ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]))
        audio.start {}
        audio.closeWrite()
        assertTrue("end of audio leaves the read end for the service", open { pipe[0].fd })
        audio.closeRead()
        assertThrows(IllegalStateException::class.java) { pipe[0].fd }
    }

    @Test
    fun `a start that throws releases both ends so the next engine can run`() {
        val pipe = ParcelFileDescriptor.createPipe()
        val audio = SystemAsrAudioPipe(pipe[0], ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]))
        val error = assertThrows(IllegalStateException::class.java) {
            audio.start { throw IllegalStateException("startListening") }
        }
        assertEquals("startListening", error.message)
        // Nothing started, so nothing may leak, and the failure must surface as a
        // reply (the plugin catches it) rather than a crash.
        assertEquals(false, audio.readOpen)
        assertEquals(false, audio.writeOpen)
        assertThrows(IllegalStateException::class.java) { pipe[0].fd }
        assertThrows(IllegalStateException::class.java) { pipe[1].fd }
    }
}