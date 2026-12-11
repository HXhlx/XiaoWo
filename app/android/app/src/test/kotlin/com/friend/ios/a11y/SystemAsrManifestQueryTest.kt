package com.friend.ios.a11y

import java.io.File
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Real-device defect D-B6b-1: with targetSdk 36 the OS applies Android 11+
 * package-visibility filtering, and because the merged manifest's `<queries>`
 * had no `android.speech.RecognitionService` intent, the system recognizer
 * (MIUI `com.xiaomi.mibrain.speech`) was invisible to this app so
 * `SpeechRecognizer.isRecognitionAvailable()` returned false and the embedded
 * backend's `local-asr-system` card fell back to SenseVoice on phones that do
 * have a recognizer.
 *
 * Guards the source manifest (which is what Gradle merges, so a query inserted
 * there reaches the merged manifest) against regressing to the filter-less
 * shape that hides the recognizer. Runs in the L3 JVM unit-test channel.
 */
class SystemAsrManifestQueryTest {

    @Test
    fun `main manifest declares the recognition-service package visibility query`() {
        val relative = "app/android/app/src/main/AndroidManifest.xml"
        val manifest = generateSequence(File(System.getProperty("user.dir") ?: ".").absoluteFile) { it.parentFile }
            .map { File(it, relative) }
            .firstOrNull { it.isFile }
            ?: error("Could not locate $relative")
        val source = manifest.readText()
        assertTrue(
            "the manifest must query android.speech.RecognitionService so the recognizer is visible (D-B6b-1)",
            source.contains("android.speech.RecognitionService"),
        )
    }
}