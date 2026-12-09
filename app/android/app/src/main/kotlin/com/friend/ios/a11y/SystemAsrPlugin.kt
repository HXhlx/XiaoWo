package com.friend.ios.a11y

import android.content.Context
import android.content.Intent
import android.media.AudioFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.OutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * One-shot system speech recognizer for the embedded backend's
 * `local-asr-system` card: recognizes a complete short WAV/PCM buffer through
 * SpeechRecognizer fed over EXTRA_AUDIO_SOURCE — the same pipe shape as
 * LivePreviewPlugin's streaming session, but the audio is written once and
 * the pipe closed; no segmented restarts. On MIUI the recognition service is
 * the 小爱 voice engine.
 *
 * Channel: `com.omi/system_asr`, method `recognize` with arguments
 * `{wav: Uint8List, language: String?}` replying `{ok: true, text}` or
 * `{ok: false, reason}`. Below API 33 or with no recognition service the
 * reply is `{ok: false, reason: "unavailable"}` so the Dart provider chain
 * falls to the next card.
 */
class SystemAsrPlugin private constructor(private val context: Context) : MethodChannel.MethodCallHandler {

    companion object {
        private const val TAG = "OmiSystemAsr"
        private const val MIN_TIMEOUT_MS = 10_000L

        fun register(context: Context, engine: FlutterEngine) {
            MethodChannel(engine.dartExecutor.binaryMessenger, "com.omi/system_asr")
                .setMethodCallHandler(SystemAsrPlugin(context.applicationContext))
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private val writer: ExecutorService = Executors.newSingleThreadExecutor { Thread(it, "omi-system-asr-pcm") }

    private fun recognizerAvailable(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && SpeechRecognizer.isRecognitionAvailable(context)

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "available") {
            result.success(recognizerAvailable())
            return
        }
        if (call.method != "recognize") {
            result.notImplemented()
            return
        }
        if (!recognizerAvailable()) {
            result.success(mapOf("ok" to false, "reason" to "unavailable"))
            return
        }
        val wav = call.argument<ByteArray>("wav")
        if (wav == null || wav.isEmpty()) {
            result.success(mapOf("ok" to false, "reason" to "empty_audio"))
            return
        }
        // Parse the container off the main thread; recognition starts on the
        // main looper once the PCM shape is known.
        writer.execute {
            val pcm = pcmOf(wav)
            main.post { recognize(pcm, call.argument<String>("language"), result) }
        }
    }

    /** Main looper (the MethodChannel thread is main). */
    private fun recognize(pcm: Pcm, language: String?, result: MethodChannel.Result) {
        val recognizer = try {
            SpeechRecognizer.createSpeechRecognizer(context)
        } catch (error: Exception) {
            Log.w(TAG, "recognizer unavailable: ${error.javaClass.simpleName}")
            result.success(mapOf("ok" to false, "reason" to "unavailable"))
            return
        }

        var output: OutputStream? = null
        var done = false
        var timeoutRunnable: Runnable? = null
        fun finish(reply: Map<String, Any>) {
            if (done) return
            done = true
            // Remove only this call's timeout: removeCallbacksAndMessages(null)
            // would kill a concurrent second recognize's timeout too.
            timeoutRunnable?.let(main::removeCallbacks)
            // Close from the writer thread so a write still in flight dies
            // before the stream is released.
            val stream = output
            output = null
            writer.execute { runCatching { stream?.close() } }
            runCatching { recognizer.cancel() }
            runCatching { recognizer.destroy() }
            result.success(reply)
        }

        recognizer.setRecognitionListener(object : RecognitionListener {
            override fun onResults(results: Bundle?) {
                val text = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull().orEmpty()
                finish(mapOf("ok" to true, "text" to text))
            }

            override fun onError(error: Int) {
                // Silence is an answer, not a failure: an empty transcript
                // must not make the chain re-run the audio on the next card.
                if (error == SpeechRecognizer.ERROR_NO_MATCH || error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT) {
                    finish(mapOf("ok" to true, "text" to ""))
                } else {
                    Log.w(TAG, "system recognizer error $error")
                    finish(mapOf("ok" to false, "reason" to "error_$error"))
                }
            }

            override fun onReadyForSpeech(params: Bundle?) {}
            override fun onBeginningOfSpeech() {}
            override fun onRmsChanged(rmsdB: Float) {}
            override fun onBufferReceived(buffer: ByteArray?) {}
            override fun onEndOfSpeech() {}
            override fun onPartialResults(partialResults: Bundle?) {}
            override fun onEvent(eventType: Int, params: Bundle?) {}
        })

        val pipe = ParcelFileDescriptor.createPipe()
        val read = pipe[0]
        val write = pipe[1]
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, language ?: Locale.getDefault().toLanguageTag())
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, read)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, pcm.channels)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, pcm.sampleRate)
        }
        try {
            recognizer.startListening(intent)
        } catch (error: Throwable) {
            // Nothing started: both pipe ends must be released here.
            runCatching { read.close() }
            runCatching { write.close() }
            runCatching { recognizer.destroy() }
            Log.w(TAG, "startListening failed: ${error.javaClass.simpleName}")
            result.success(mapOf("ok" to false, "reason" to "unavailable"))
            return
        }
        // The service duplicates the read end; closing ours signals nothing
        // else will be written to this pipe (same shape as LivePreviewPlugin).
        runCatching { read.close() }
        output = ParcelFileDescriptor.AutoCloseOutputStream(write)
        // Write the whole clip, then close: end of stream = end of audio, the
        // recognizer answers onResults/onError and finish() destroys it.
        writer.execute {
            val stream = output
            try {
                stream?.write(pcm.bytes)
            } catch (_: Exception) {
                // The recognizer closed its end; onError/finish handles it.
            } finally {
                runCatching { stream?.close() }
            }
        }
        // Long clips need proportionally longer than a fixed 10 s before the
        // timeout is believable: 2x the audio duration, never under 10 s.
        val durationMs = pcm.bytes.size * 1000L / (2 * pcm.channels * pcm.sampleRate)
        val timeoutMs = maxOf(MIN_TIMEOUT_MS, 2 * durationMs)
        timeoutRunnable = Runnable { finish(mapOf("ok" to false, "reason" to "timeout")) }
        main.postDelayed(timeoutRunnable, timeoutMs)
    }
}

/** Bare PCM16 payload plus its format, from a WAV container or raw input. */
internal data class Pcm(val bytes: ByteArray, val sampleRate: Int, val channels: Int, val dataOffset: Int) {
    val dataLength: Int get() = bytes.size
}

/**
 * Minimal WAV parse: walks the RIFF chunks for `fmt ` and `data`. Anything
 * without a RIFF/WAVE header is treated as bare 16 kHz mono PCM. Pure (no
 * Android types) so the JVM test covers it directly.
 */
internal fun pcmOf(wav: ByteArray): Pcm {
    if (wav.size < 44 || wav.copyOfRange(0, 4).toString(Charsets.US_ASCII) != "RIFF" ||
        wav.copyOfRange(8, 12).toString(Charsets.US_ASCII) != "WAVE"
    ) {
        return Pcm(wav, 16_000, 1, 0)
    }
    val bd = ByteBuffer.wrap(wav).order(ByteOrder.LITTLE_ENDIAN)
    bd.position(12)
    var rate = 16_000
    var channels = 1
    var data: ByteArray? = null
    var dataOffset = 44
    while (bd.remaining() >= 8 && data == null) {
        val pos = bd.position()
        val id = wav.copyOfRange(pos, pos + 4).toString(Charsets.US_ASCII)
        bd.position(pos + 4) // consume the chunk id before reading its size
        val size = bd.int
        val body = bd.position()
        val end = minOf(body + size, bd.limit())
        if (id == "fmt " && end - body >= 16) {
            bd.short // audio format (1 = PCM)
            channels = bd.short.toInt()
            rate = bd.int
        } else if (id == "data") {
            dataOffset = body
            data = if (body < end) wav.copyOfRange(body, end) else ByteArray(0)
        }
        bd.position(minOf(end + (size and 1), bd.limit())) // chunks are word-aligned
    }
    // Header present but no data chunk found: fall back to the canonical
    // 44-byte layout every client of this backend writes.
    return Pcm(data ?: wav.copyOfRange(44, wav.size), rate, channels, dataOffset)
}
