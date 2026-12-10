package com.friend.ios.phonemic

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Route policy for recording through a Bluetooth headset mic (owner decision
 * 2026-12-09). Pure JVM: no Android framework is touched. No existing test
 * covers HeadsetMicPolicy (it is new in this change).
 */
class HeadsetMicPolicyTest {

    @Test
    fun `headset mic is used when enabled, a headset is present, and the sco route is up`() {
        assertEquals(
            HeadsetMicPolicy.Route.HeadsetSco,
            HeadsetMicPolicy.decide(enabled = true, headsetWithMic = true, scoRouteReady = true),
        )
    }

    @Test
    fun `setting off falls back to the phone mic even with a ready headset`() {
        assertEquals(
            HeadsetMicPolicy.Route.PhoneMic,
            HeadsetMicPolicy.decide(enabled = false, headsetWithMic = true, scoRouteReady = true),
        )
    }

    @Test
    fun `no headset with mic falls back to the phone mic`() {
        assertEquals(
            HeadsetMicPolicy.Route.PhoneMic,
            HeadsetMicPolicy.decide(enabled = true, headsetWithMic = false, scoRouteReady = false),
        )
    }

    @Test
    fun `a headset whose sco route never came up falls back to the phone mic`() {
        assertEquals(
            HeadsetMicPolicy.Route.PhoneMic,
            HeadsetMicPolicy.decide(enabled = true, headsetWithMic = true, scoRouteReady = false),
        )
    }

    @Test
    fun `only a headset route falls back when the headset is lost mid-recording`() {
        val sco = HeadsetMicPolicy.Route.HeadsetSco
        val mic = HeadsetMicPolicy.Route.PhoneMic
        assertTrue(HeadsetMicPolicy.shouldFallBackToPhoneMic(sco, headsetWithMic = false, scoRouteReady = false))
        assertTrue(HeadsetMicPolicy.shouldFallBackToPhoneMic(sco, headsetWithMic = true, scoRouteReady = false))
        assertFalse(HeadsetMicPolicy.shouldFallBackToPhoneMic(sco, headsetWithMic = true, scoRouteReady = true))
        // A phone-mic capture has nothing to fall back from.
        assertFalse(HeadsetMicPolicy.shouldFallBackToPhoneMic(mic, headsetWithMic = false, scoRouteReady = false))
    }

    @Test
    fun `audio source follows the chosen route`() {
        assertEquals(6, HeadsetMicPolicy.audioSourceFor(HeadsetMicPolicy.Route.HeadsetSco))
        assertEquals(1, HeadsetMicPolicy.audioSourceFor(HeadsetMicPolicy.Route.PhoneMic))
    }

    @Test
    fun `only the headset route lifts the input, and by the measured factor`() {
        // D-B6-3: the SCO capture was ~140x below the phone mic, so the locked
        // silence gate dropped every recording. x32 clears the gate with margin.
        assertEquals(32, HeadsetMicPolicy.inputGainFor(HeadsetMicPolicy.Route.HeadsetSco))
        assertEquals(1, HeadsetMicPolicy.inputGainFor(HeadsetMicPolicy.Route.PhoneMic))
    }
}