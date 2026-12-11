package com.friend.ios.phonemic

/**
 * Pure route decision for "record through the Bluetooth headset's microphone"
 * (owner decision 2026-12-09: a connected HFP headset — a neckloop is one — is
 * used as the recording mic by default, falling back to the phone mic).
 *
 * No Android types here, so it is unit-testable on the JVM. The controller asks
 * [decide] once per bring-up; the ports turn the answer into AudioManager calls.
 */
object HeadsetMicPolicy {
    /**
     * What the engine should record from.
     *
     * - [PhoneMic]: capture as before (MediaRecorder.AudioSource.MIC, phone mic).
     * - [HeadsetSco]: route through the headset; the caller enters the SCO route
     *   (setCommunicationDevice / startBluetoothSco) before starting the engine and
     *   pins the engine to the SCO input device. If the route cannot be entered the
     *   caller falls back to [PhoneMic] — capture never stops.
     */
    enum class Route { PhoneMic, HeadsetSco }

    /**
     * @param enabled          the "use Bluetooth headset to record" setting (default on)
     * @param headsetWithMic   an HFP headset exposing a SCO input device is connected
     * @param scoRouteReady    the SCO communication route is already up
     */
    fun decide(enabled: Boolean, headsetWithMic: Boolean, scoRouteReady: Boolean): Route =
        if (enabled && headsetWithMic && scoRouteReady) Route.HeadsetSco else Route.PhoneMic

    /**
     * Whether a *running* capture must fall back to the phone mic because the headset
     * went away (disconnected, or the SCO route dropped). Capture keeps going: the
     * controller rebuilds onto the phone mic instead of failing.
     */
    fun shouldFallBackToPhoneMic(currentRoute: Route, headsetWithMic: Boolean, scoRouteReady: Boolean): Boolean =
        currentRoute == Route.HeadsetSco && !(headsetWithMic && scoRouteReady)

    /** AudioSource the engine should use for [route] (an int so this file stays Android-free). */
    fun audioSourceFor(route: Route): Int =
        when (route) {
            Route.HeadsetSco -> 6 // MediaRecorder.AudioSource.VOICE_COMMUNICATION
            Route.PhoneMic -> 1 // MediaRecorder.AudioSource.MIC
        }

    /**
     * Fixed PCM16 gain applied to a SCO headset capture on top of the source.
     *
     * A real-device (K40 + Artone 3, HFP/SCO) WAL decoded to meanAbs 13, peak
     * 435, loudest-second 26 — about 140× below the phone mic's speech level on
     * the same test audio — so the silence gate (mean<150 && loudest<300) threw
     * every headset recording away (defect D-B6-3). The gate is owner-locked, so
     * the recording side is what rises: ×32 lifts that capture to mean ~416 /
     * loudest ~832, over the gate, while a real SCO voice peaks near full scale
     * and is soft-clipped (never inverted) rather than destroyed. Room noise
     * amplified this way still transcribes to punctuation, which the word gate
     * then drops — gain never mints a conversation on its own.
     */
    fun inputGainFor(route: Route): Int =
        when (route) {
            Route.HeadsetSco -> 32
            Route.PhoneMic -> 1
        }
}