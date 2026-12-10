package com.friend.ios.phonemic

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build

/**
 * Narrow execution/environment ports for the phone-mic controller policy
 * (SCA-491 / C5).
 *
 * The controller owns every capture lifecycle decision; these interfaces are
 * the only Android surface it touches. The production wiring
 * ([PhoneMicControllerPorts.production]) lives at the bottom of this file and
 * compiles everywhere the app compiles.
 *
 * No policy lives in this file: signatures and production adapters only.
 */

/** Everything the controller emits toward Dart. */
interface PhoneMicEventSink {
    fun onAudioFrame(pcm16leMono16k: ByteArray, sessionId: Long)

    fun onStateChanged(state: PhoneMicCaptureState, sessionId: Long)

    fun onCaptureError(code: String, message: String, sessionId: Long)

    fun onBatchProgress(capturedSeconds: Double, sessionId: Long)
}

/** The single "main" execution context: posting, delayed posting, uptime. */
interface PhoneMicMainLoop {
    /** Serial, FIFO — same guarantee as the Android main thread. */
    fun post(block: () -> Unit)

    /** Schedule [block] after [delayMs]; cancellable by [token] identity. */
    fun postDelayed(token: Any, delayMs: Long, block: () -> Unit)

    fun cancel(token: Any)

    fun uptimeMillis(): Long

    /** True while executing on the loop itself (Looper.myLooper() parity). */
    val isCurrent: Boolean
}

/** The engine surface the controller drives (one instance per bring-up). */
interface PhoneMicEngineHandle {
    @Throws(Throwable::class)
    fun start()

    fun teardown()

    val audioSessionId: Int
    val lastDataUptimeMs: Long
}

/** Policy-neutral recording-config snapshot (client silencing detection). */
data class PhoneMicRecordingConfig(
    val clientAudioSessionId: Int,
    val clientSilenced: Boolean,
)

/** Serial task queue for chunk handoff to the emitter (one thread in production). */
interface PhoneMicTaskQueue {
    fun execute(task: () -> Unit)
}

/** Log level used by [PhoneMicControllerPorts.log]. */
enum class PhoneMicLogLevel { INFO, WARN }

/**
 * Every Android/OS effect the controller depends on. Constructed once per
 * controller; [production] wires the real stack.
 */
class PhoneMicControllerPorts internal constructor(
    val main: PhoneMicMainLoop,
    val audioQueue: PhoneMicTaskQueue,
    val checkRecordAudioPermission: () -> Boolean,
    /** Current AudioManager mode int (compare with AudioManager.MODE_* constants). */
    val audioMode: () -> Int,
    val activeRecordingConfigs: () -> List<PhoneMicRecordingConfig>,
    /** Register (non-null) / unregister (null) the recording-config listener. */
    val setRecordingConfigListener: (((List<PhoneMicRecordingConfig>) -> Unit)?) -> Unit,
    val startForegroundService: () -> Boolean,
    val stopForegroundService: () -> Unit,
    /** True when a connected headset (A2DP+HFP) exposes a SCO input device. */
    val headsetMicAvailable: () -> Boolean,
    /** Enter the call/SCO route so the headset mic carries the input. Returns routed. */
    val enterScoRoute: () -> Boolean,
    /** Leave the SCO route (restore A2DP / MODE_NORMAL). Idempotent. */
    val exitScoRoute: () -> Unit,
    /**
     * Whether the SCO communication route is currently up. Notes for the controller's
     * D-B6b-2 handling: `setCommunicationDevice` returns before MIUI actually raises the
     * SCO device (~1 s later), so a value read immediately after [enterScoRoute] is usually
     * false even though the route is on its way. The controller polls this for up to
     * [PhoneMicController.SCO_WAIT_MAX_MS] before deciding.
     */
    val scoRouteReady: () -> Boolean,
    /** The SCO input device for the current headset route (null when not routed). */
    val scoInputDevice: () -> android.media.AudioDeviceInfo?,
    val makeEngine: (
        audioSource: Int,
        inputGain: Int,
        preferredInputDevice: android.media.AudioDeviceInfo?,
        onChunk: (ByteArray) -> Unit,
        onReadError: (Int) -> Unit,
    ) -> PhoneMicEngineHandle,
    val log: (level: PhoneMicLogLevel, tag: String, message: String, error: Throwable?) -> Unit,
) {
    companion object {
        /** The real Android stack: Handler main loop, AudioRecord engines, mic FGS. */
        fun production(application: android.app.Application): PhoneMicControllerPorts {
            val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
            val main = object : PhoneMicMainLoop {
                override fun post(block: () -> Unit) {
                    mainHandler.post(block)
                }

                override fun postDelayed(token: Any, delayMs: Long, block: () -> Unit) {
                    mainHandler.postDelayed(Runnable(block), delayMs)
                }

                override fun cancel(token: Any) {
                    if (token is Runnable) mainHandler.removeCallbacks(token)
                }

                override fun uptimeMillis(): Long = android.os.SystemClock.uptimeMillis()

                override val isCurrent: Boolean
                    get() = android.os.Looper.myLooper() == android.os.Looper.getMainLooper()
            }
            val audioManager =
                application.getSystemService(android.content.Context.AUDIO_SERVICE) as android.media.AudioManager
            var registeredCallback: android.media.AudioManager.AudioRecordingCallback? = null

            fun toSnapshot(config: android.media.AudioRecordingConfiguration) =
                PhoneMicRecordingConfig(config.clientAudioSessionId, config.isClientSilenced)

            return PhoneMicControllerPorts(
                main = main,
                audioQueue = object : PhoneMicTaskQueue {
                    private val executor = java.util.concurrent.Executors.newSingleThreadExecutor { runnable ->
                        Thread(runnable, "PhoneMicAudio")
                    }

                    override fun execute(task: () -> Unit) {
                        executor.execute(task)
                    }
                },
                checkRecordAudioPermission = {
                    androidx.core.content.ContextCompat.checkSelfPermission(
                        application,
                        android.Manifest.permission.RECORD_AUDIO,
                    ) == android.content.pm.PackageManager.PERMISSION_GRANTED
                },
                audioMode = { audioManager.mode },
                activeRecordingConfigs = { audioManager.activeRecordingConfigurations.map(::toSnapshot) },
                setRecordingConfigListener = { listener ->
                    registeredCallback?.let { audioManager.unregisterAudioRecordingCallback(it) }
                    registeredCallback = null
                    if (listener != null) {
                        val callback = object : android.media.AudioManager.AudioRecordingCallback() {
                            override fun onRecordingConfigChanged(configs: MutableList<android.media.AudioRecordingConfiguration>) {
                                listener(configs.map(::toSnapshot))
                            }
                        }
                        audioManager.registerAudioRecordingCallback(callback, mainHandler)
                        registeredCallback = callback
                    }
                },
                startForegroundService = { PhoneMicForegroundService.start(application) },
                stopForegroundService = { PhoneMicForegroundService.stop(application) },
                headsetMicAvailable = {
                    val sco = availableScoInput(audioManager)
                    if (sco != null) {
                        android.util.Log.i("PhoneMic.Route", "headset mic available: input=${sco.productName}")
                        true
                    } else {
                        false
                    }
                },
                enterScoRoute = { enterSco(audioManager) },
                exitScoRoute = { exitSco(audioManager) },
                scoRouteReady = { scoReady(audioManager) },
                scoInputDevice = { availableScoInput(audioManager) },
                makeEngine = { audioSource, inputGain, preferredInput, onChunk, onReadError ->
                    val engine = PhoneMicCaptureEngine(
                        onChunk = onChunk,
                        onReadError = onReadError,
                        audioSource = audioSource,
                        inputGain = inputGain,
                    )
                    val pinInput = preferredInput
                    object : PhoneMicEngineHandle {
                        override fun start() = engine.start(pinInput)

                        override fun teardown() = engine.teardown()

                        override val audioSessionId: Int
                            get() = engine.audioSessionId

                        override val lastDataUptimeMs: Long
                            get() = engine.lastDataUptimeMs
                    }
                },
                log = { level, tag, message, error ->
                    when (level) {
                        PhoneMicLogLevel.INFO -> android.util.Log.i(tag, message, error)
                        PhoneMicLogLevel.WARN -> android.util.Log.w(tag, message, error)
                    }
                },
            )
        }
    }
}

/** Adapts the Pigeon [PhoneMicFlutterApi] onto [PhoneMicEventSink]. */
class PhoneMicFlutterApiEventSink(private val api: PhoneMicFlutterApi) : PhoneMicEventSink {
    override fun onAudioFrame(pcm16leMono16k: ByteArray, sessionId: Long) {
        api.onAudioFrame(pcm16leMono16k, sessionId) {}
    }

    override fun onStateChanged(state: PhoneMicCaptureState, sessionId: Long) {
        api.onStateChanged(state, sessionId) {}
    }

    override fun onCaptureError(code: String, message: String, sessionId: Long) {
        api.onCaptureError(code, message, sessionId) {}
    }

    override fun onBatchProgress(capturedSeconds: Double, sessionId: Long) {
        api.onBatchProgress(capturedSeconds, sessionId) {}
    }
}

// SCO conversation-route helpers, ported from the owner's cochlearimplant_flutter
// BluetoothHeadsetLayer (read-only reference) but owning the AudioManager only, not
// audio focus or the SCO broadcast: capture never requests focus (the phone-mic
// engine never does), and abandoning focus in [exitSco] is what hands A2DP back.
@SuppressLint("MissingPermission")
private fun availableScoInput(am: AudioManager): AudioDeviceInfo? {
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return null // needs setCommunicationDevice
    return am.availableCommunicationDevices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO }
}

private fun scoReady(am: AudioManager): Boolean {
    val sco = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
        am.communicationDevice?.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO
    } else {
        false
    }
    return sco || (Build.VERSION.SDK_INT < Build.VERSION_CODES.S && am.isBluetoothScoOn)
}

private fun enterSco(am: AudioManager): Boolean {
    val sco = availableScoInput(am)
    if (sco == null) return false
    return try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            am.mode = AudioManager.MODE_IN_COMMUNICATION
            am.setCommunicationDevice(sco)
            am.communicationDevice?.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO
        } else {
            am.startBluetoothSco()
            am.isBluetoothScoOn = true
            am.mode = AudioManager.MODE_IN_COMMUNICATION
            am.isBluetoothScoOn
        }
    } catch (t: Throwable) {
        android.util.Log.w("PhoneMic.Route", "enterSco failed: ${t.message}")
        try {
            am.mode = AudioManager.MODE_NORMAL
        } catch (_: Throwable) {}
        false
    }
}

private fun exitSco(am: AudioManager) {
    try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            am.clearCommunicationDevice()
        }
        if (am.isBluetoothScoOn) {
            am.stopBluetoothSco()
            am.isBluetoothScoOn = false
        }
        am.mode = AudioManager.MODE_NORMAL
    } catch (t: Throwable) {
        android.util.Log.w("PhoneMic.Route", "exitSco failed: ${t.message}")
    }
}
