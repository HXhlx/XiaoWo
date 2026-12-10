package com.friend.ios.phonemic

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * D-B6b-2: the batch recorder asked for the headset SCO route synchronously, but MIUI
 * raises the SCO communication device ~1 s later, so the read-back saw the phone mic and
 * the ×32 gain never applied (recorded WALs were near-silent). The controller now waits
 * up to SCO_WAIT_MAX_MS for the route before building the engine, and the heartbeat switches
 * a running phone-mic capture onto SCO if it appears later.
 *
 * Pure JVM: every Android effect is a fake port; a manual main loop advances time. No
 * AudioRecord, no Handler.
 */
class PhoneMicScoRouteTest {

    /** Records what the controller asked the engine to record from. */
    private data class EngineStart(val audioSource: Int, val inputGain: Int)

    private class Harness(var headsetAvailable: Boolean = true) {
        val main = ManualMainLoop()
        val engines = mutableListOf<EngineStart>()
        var scoReady = false
        var scoRequested = false

        fun controller(): PhoneMicController {
            val ports = PhoneMicControllerPorts(
                main = main,
                audioQueue = object : PhoneMicTaskQueue {
                    override fun execute(task: () -> Unit) = task()
                },
                checkRecordAudioPermission = { true },
                audioMode = { 0 },
                activeRecordingConfigs = { emptyList() },
                setRecordingConfigListener = {},
                startForegroundService = { true },
                stopForegroundService = {},
                headsetMicAvailable = { headsetAvailable },
                enterScoRoute = {
                    scoRequested = true
                    // MIUI: requested now but not ready synchronously; readiness is polled.
                    scoReady
                },
                exitScoRoute = { scoReady = false },
                scoRouteReady = { scoReady },
                scoInputDevice = { null },
                makeEngine = { audioSource, inputGain, _, _, _ ->
                    engines.add(EngineStart(audioSource, inputGain))
                    object : PhoneMicEngineHandle {
                        override val audioSessionId: Int = 1
                        override val lastDataUptimeMs: Long = main.time
                        override fun start() {}
                        override fun teardown() {}
                    }
                },
                log = { _, _, _, _ -> },
            )
            return PhoneMicController.forReplay(ports).also {
                it.bindEventSinkForReplay(object : PhoneMicEventSink {
                    override fun onAudioFrame(pcm16leMono16k: ByteArray, sessionId: Long) {}
                    override fun onStateChanged(state: PhoneMicCaptureState, sessionId: Long) {}
                    override fun onCaptureError(code: String, message: String, sessionId: Long) {}
                    override fun onBatchProgress(capturedSeconds: Double, sessionId: Long) {}
                })
            }
        }
    }

    @Test
    fun `sco route that arrives late is waited for and the headset gain applies`() {
        val h = Harness(headsetAvailable = true)
        val controller = h.controller()
        var started = false
        controller.start(PhoneMicCaptureMode.STREAM, 1L, useHeadsetMic = true) { started = true }

        // The synchronous read-back is NOT ready (MIUI): the controller must wait, not build
        // a phone-mic engine on the first attempt.
        assertFalse("must not start a phone-mic engine while the route is still coming up", started)
        assertTrue("the SCO route must have been requested", h.scoRequested)
        assertTrue("no engine may be built before the route resolves", h.engines.isEmpty())

        // Drain polls half-way through the wait budget, then flip SCO ready and finish it.
        h.main.advance(PhoneMicScoWait.MAX_MS / 2)
        h.scoReady = true
        h.main.advance(PhoneMicScoWait.MAX_MS + 1)

        assertTrue("start must resolve once the route is up", started)
        assertEquals(1, h.engines.size)
        // Headset route: VOICE_COMMUNICATION (6) and the ×32 gain.
        assertEquals(6, h.engines.single().audioSource)
        assertEquals(32, h.engines.single().inputGain)
    }

    @Test
    fun `sco route that never arrives falls back to the phone mic with gain 1`() {
        val h = Harness(headsetAvailable = true)
        val controller = h.controller()
        var started = false
        controller.start(PhoneMicCaptureMode.STREAM, 2L, useHeadsetMic = true) { started = true }

        // SCO never becomes ready; advance past the whole bounded wait.
        h.main.advance(PhoneMicScoWait.MAX_MS + 1)

        assertTrue("capture still starts after the bounded wait", started)
        assertEquals(1, h.engines.size)
        // Phone mic: MIC (1) and gain 1 — the ×32 must NOT apply to the phone mic.
        assertEquals(1, h.engines.single().audioSource)
        assertEquals(1, h.engines.single().inputGain)
    }

    @Test
    fun `a headset turned off never waits and records the phone mic`() {
        val h = Harness(headsetAvailable = true)
        val controller = h.controller()
        var started = false
        controller.start(PhoneMicCaptureMode.STREAM, 3L, useHeadsetMic = false) { started = true }
        h.main.drain()

        assertTrue(started)
        assertEquals(1, h.engines.size)
        assertEquals(1, h.engines.single().audioSource)
        assertEquals(1, h.engines.single().inputGain)
        assertFalse("a phone-mic-only start must not request SCO", h.scoRequested)
    }

    @Test
    fun `a stopped capture does not switch to the headset afterwards`() {
        val h = Harness(headsetAvailable = true)
        val controller = h.controller()
        controller.start(PhoneMicCaptureMode.STREAM, 4L, useHeadsetMic = true) { }
        // Route never ready: falls back to the phone mic after the bounded wait.
        h.main.advance(PhoneMicScoWait.MAX_MS + 1)
        assertEquals(1, h.engines.size)

        var stopped = false
        controller.stop { stopped = true }
        h.main.drain()
        assertTrue(stopped)

        // A late SCO route must NOT start or rebuild a stopped capture onto the headset
        // (D-B6-5 must not regress: off stays truly stopped).
        h.scoReady = true
        h.main.advance(h.main.time + 5_000)
        assertEquals("a stopped capture never starts another engine", 1, h.engines.size)
    }

    @Test
    fun `a running phone-mic capture switches to the headset when sco arrives late`() {
        val h = Harness(headsetAvailable = true)
        val controller = h.controller()
        controller.start(PhoneMicCaptureMode.STREAM, 5L, useHeadsetMic = true) { }
        // SCO never became ready, so the first engine is the phone mic (gain 1), then the
        // heartbeat notices the route appeared and rebuilds onto the headset.
        h.main.advance(PhoneMicScoWait.MAX_MS + 1)
        assertEquals("an unready route starts on the phone mic", 1, h.engines.size)
        assertEquals(1, h.engines.first().audioSource)
        assertEquals(1, h.engines.first().inputGain)

        // The heartbeat runs every second; route now ready mid-capture.
        h.scoReady = true
        h.main.advance(h.main.time + 2_000)
        // The switch rebuilds a second engine on the headset route with the ×32 gain.
        assertEquals("the capture must switch onto the headset once SCO is up", 2, h.engines.size)
        assertEquals(6, h.engines.last().audioSource)
        assertEquals(32, h.engines.last().inputGain)
    }
}

/** Exposes the SCO wait bound so the test advances past it without a magic literal. */
internal object PhoneMicScoWait {
    // Mirrors PhoneMicController.SCO_WAIT_MAX_MS; kept here to assert the bound without
    // widening the private constant's visibility.
    const val MAX_MS = 2000L
}

/** Minimal deterministic main loop: posts and delayed posts, advanced by test time. */
private class ManualMainLoop : PhoneMicMainLoop {
    var time = 0L
    private var seq = 0L
    private val due = mutableMapOf<Long, Long>() // id -> dueMs
    private val blocks = mutableMapOf<Long, () -> Unit>()

    override fun post(block: () -> Unit) = enqueue(0L, block)

    override fun postDelayed(token: Any, delayMs: Long, block: () -> Unit) = enqueue(delayMs, block)

    // Tokens are not tied to tasks; cancellation is unused by these flows (the stopped
    // capture is guarded by state, not by a pending poll).
    override fun cancel(token: Any) {}

    override fun uptimeMillis(): Long = time

    override val isCurrent: Boolean get() = true

    private fun enqueue(delayMs: Long, block: () -> Unit) {
        val id = seq++
        due[id] = time + delayMs
        blocks[id] = block
    }

    /** Run every already-due task (in due order) without advancing time. */
    fun drain() {
        while (true) {
            val next = due.entries.filter { it.value <= time }.minByOrNull { it.value } ?: break
            due.remove(next.key)
            blocks.remove(next.key)?.invoke()
        }
    }

    /** Jump time up to [target], running each task at its due time in order. */
    fun advance(target: Long) {
        while (true) {
            val next = due.entries.filter { it.value <= target }.minByOrNull { it.value } ?: break
            time = maxOf(time, next.value)
            due.remove(next.key)
            blocks.remove(next.key)?.invoke()
        }
        time = maxOf(time, target)
    }
}