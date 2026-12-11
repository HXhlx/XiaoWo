package com.friend.ios.location

import android.content.Context
import io.flutter.embedding.engine.FlutterEngine
import com.pravera.flutter_foreground_task.FlutterForegroundTaskLifecycleListener
import com.pravera.flutter_foreground_task.FlutterForegroundTaskPlugin
import com.pravera.flutter_foreground_task.FlutterForegroundTaskStarter

/**
 * Registers [LocationHostApi] on the foreground task's own FlutterEngine. utils/audio/foreground.dart
 * refreshes location from that headless isolate, whose engine only auto-registers plugins; the app's
 * MainActivity channels do not reach it. Registered once from MainActivity's configureFlutterEngine.
 */
object ForegroundTaskLocationBridge : FlutterForegroundTaskLifecycleListener {
    private var appContext: Context? = null
    private var registered = false

    fun attach(applicationContext: Context) {
        appContext = applicationContext
        if (registered) return
        registered = true
        FlutterForegroundTaskPlugin.addTaskLifecycleListener(this)
    }

    override fun onEngineCreate(flutterEngine: FlutterEngine?) {
        val context = appContext ?: return
        val engine = flutterEngine ?: return
        LocationHostApi.setUp(engine.dartExecutor.binaryMessenger, LocationHostApiImpl(context))
    }

    override fun onTaskStart(starter: FlutterForegroundTaskStarter) {}
    override fun onTaskRepeatEvent() {}
    override fun onTaskDestroy() {}
    override fun onEngineWillDestroy() {}
}