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
}